#!/bin/bash
#############################################
# Cipi — Sync (Export / Import / List)
#############################################

# The time of a notification is common.sh's (and follows `cipi notification
# timezone`); loaded on its own, this file still has a clock.
declare -f notify_now >/dev/null 2>&1 || notify_now() { date "$@" '+%Y-%m-%d %H:%M:%S %Z'; }

# Set by _sync_export when called from _sync_push (avoids glob lookup)
_SYNC_LAST_ARCHIVE=""
# What an export did not take, or an import did not find, and the app is not
# whole without: said again next to COMPLETE, where it is read.
_SYNC_MISSING=()

sync_command() {
    local sub="${1:-}"; shift||true
    case "$sub" in
        export) _sync_export "$@" ;;
        import) _sync_import "$@" ;;
        list)   _sync_list "$@" ;;
        push)   _sync_push "$@" ;;
        check)  _sync_check "$@" ;;
        trust)  _sync_trust "$@" ;;
        untrust) _sync_untrust "$@" ;;
        pubkey) _sync_pubkey "$@" ;;
        *) error "Use: export import list push check trust untrust pubkey"; exit 1 ;;
    esac
}

# ── EXPORT ────────────────────────────────────────────────────

# One file of an app's home into the export, read as the app's user. A file
# that is not there, or that its own user cannot read, is left out. The copy
# gets the mode `cp` gave it — the file's own, under umask 022 — because
# `cipi sync import` copies it on as it finds it.
_sync_export_copy() {   # <app> <file> <destination>
    local m=""
    [[ -f "$2" ]] || return 0
    ( umask 077; app_read "$1" "$2" > "$3" ) 2>/dev/null || { rm -f "$3"; return 0; }
    m=$(app_as "$1" stat -L -c '%a' -- "$2" 2>/dev/null < /dev/null || true)
    if [[ "$m" =~ ^[0-7]{3,4}$ ]]; then
        chmod "$(printf '%o' $(( 8#$m & 8#755 )))" "$3" 2>/dev/null || true
    fi
    return 0
}
# The deploy token of a repository on Hub (git.sh), which has no SSH: it goes
# with the keys, as what reads the repository on the server the app comes to.
# One that server has already asked Hub for (cipi app create) is left alone.
_sync_git_credentials() {   # <app> <archive dir of the app>
    local app="$1" from="${2}/git-credentials" file host
    [[ -f "$from" ]] || return 0
    # shellcheck source=/dev/null
    declare -f _hub_credentials_config >/dev/null 2>&1 || source "${CIPI_LIB}/git.sh"
    file=$(_hub_credentials_file "$app")
    [[ -f "$file" ]] && return 0
    if app_mkdir "$app" "${file%/*}" 700 && app_write "$app" "$file" 600 < "$from"; then
        while IFS= read -r host; do
            _hub_credentials_config "$app" "$host" || true
        done < <(sed -nE 's|^https://[^@/]+@([A-Za-z0-9.-]+(:[0-9]+)?)/.*|\1|p' "$from" | sort -u)
        success "Deploy token (restored from source)"
    else
        warn "The deploy token could not be written — cipi git refresh ${app}"
    fi
    return 0
}
# shared/storage as a tar.gz, made by the app's user. A second try after
# handing the tree back, for files root left there (see _app_reown).
_sync_export_storage() {   # <app> <archive>
    local app="$1" out="$2"
    app_as "$app" tar -czf - -C "/home/${app}/shared" storage/ > "$out" 2>/dev/null < /dev/null && return 0
    _app_reown "$app" "/home/${app}/shared/storage" || return 1
    app_as "$app" tar -czf - -C "/home/${app}/shared" storage/ > "$out" 2>/dev/null < /dev/null
}
# shared/storage back from a tar.gz, unpacked by the app's user with the
# modes it was packed with (-p: what tar does for root on its own).
_sync_import_storage() {   # <app> <archive>
    local app="$1" in="$2" dest="/home/${1}/shared/"
    app_as "$app" tar -xzpf - -C "$dest" < "$in" 2>/dev/null && return 0
    _app_reown "$app" "/home/${app}/shared/storage" || return 1
    app_as "$app" tar -xzpf - -C "$dest" < "$in" 2>/dev/null
}

# ── WordPress, Symfony, Laravel Rust and Laravel Go apps ──────
#
# These four are created by `cipi app create` with a type of their own —
# releases, a shared folder each in its own shape, and for Laravel Rust and
# Laravel Go the toolchain and two blue/green slots. An import does not
# rebuild that by hand: it runs the same create, with the flags the source's
# entry stands for, and then puts over it what came in the archive — the
# deploy key the repository already knows, the .env (with the database and
# the Valkey of this server), the database's data, the uploads or the
# storage, the workers and the settings `cipi app edit` and `deploy-config`
# had changed.
# A plain Node app is still left out.

# wordpress | symfony | rust | go — or nothing — for an entry of apps.json.
_sync_typed_kind() {   # <entry json>
    jq -r 'if .node_framework == "laravel-rust" then "rust"
           elif .node_framework == "laravel-go" then "go"
           elif .framework == "wordpress" or .framework == "symfony" then .framework
           else "" end' <<< "${1:-{\}}" 2>/dev/null || true
}

# The folders of shared/ an export takes for a type, beside shared/storage.
_sync_typed_shared_dirs() {   # <kind> <docroot>
    [[ "$1" == "wordpress" ]] || return 0
    declare -f fw_wp_content_dir >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
    echo "$(fw_wp_content_dir "${2:-}")/uploads"
}

# The directories an app shares beyond its type (cipi app edit
# --shared-dirs): shared-extra.tar.gz, made by the app's user, with the paths
# as they are under ~/shared. Restored into ~/shared on the target, where the
# app was created with the same list.
_sync_export_extra_shared() {   # <app> <archive dir of the app>
    local app="$1" ad="$2" list d dirs=() sz
    list=$(app_get "$app" shared_dirs 2>/dev/null || true)
    [[ -n "$list" ]] || return 0
    while IFS= read -r d; do
        [[ -n "$d" && -d "/home/${app}/shared/${d}" ]] && dirs+=("$d")
    done <<< "${list//,/$'\n'}"
    (( ${#dirs[@]} )) || return 0
    step "  Shared ${dirs[*]}..."
    if app_as "$app" tar -czf - -C "/home/${app}/shared" "${dirs[@]}" > "${ad}/shared-extra.tar.gz" 2>/dev/null < /dev/null; then
        sz=$(du -h "${ad}/shared-extra.tar.gz" | cut -f1)
        success "  ${dirs[*]} (${sz})"
    else
        warn "  ${dirs[*]} could not be archived (skipping)"
        rm -f "${ad}/shared-extra.tar.gz"
    fi
    return 0
}

_sync_import_extra_shared() {   # <app> <archive dir of the app>
    local app="$1" ad="$2"
    [[ -f "${ad}/shared-extra.tar.gz" ]] || return 0
    step "Shared directories..."
    app_as "$app" tar -xzpf - -C "/home/${app}/shared/" < "${ad}/shared-extra.tar.gz" 2>/dev/null \
        && success "Shared directories restored" || warn "Shared directories could not be restored"
    return 0
}

# An app whose database is not one of the server's (lib/app-db.sh). SQLite: its
# data goes with --with-db like any other database, as text — the file itself is
# in shared/, which only --with-storage takes. Elsewhere: the address is in the
# .env, and the data stays where it is.
_sync_export_elsewhere() {   # <app> <archive dir of the app> <with db>
    local app="$1" ad="$2" with_db="$3"
    [[ "$with_db" == "true" ]] || return 0
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/app-db.sh"
    if [[ "$(vault_read apps.json | jq -r --arg a "$app" '.[$a].aws.database.attached // false')" == "true" ]]; then
        # Its security group lets in this server and no other.
        warn "  Database: on Amazon RDS, which only this server reaches — it is not in the archive. Here: cipi db backup ${app}; there, once the app has a database: cipi db restore"
        return 0
    fi
    if ! app_db_sqlite_file "$app" >/dev/null; then
        info "  Database: not on this server ($(app_db_words "$app")) — its address goes with the .env"
        return 0
    fi
    step "  Database dump (SQLite)..."
    if app_db_sqlite_dump "$app" "${ad}/db.sqlite.gz"; then
        success "  Database (SQLite, $(du -h "${ad}/db.sqlite.gz" | cut -f1))"
    else
        warn "  Database dump failed (skipping)"
    fi
}

# The other end: the file the .env names, made new from the archive — or empty,
# when there is none and the app has none yet.
_sync_import_elsewhere() {   # <app> <archive dir of the app>
    local app="$1" ad="$2" file
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/app-db.sh"
    file=$(app_db_json "$app" | jq -r 'select(.at == "sqlite") | .file // empty')
    if [[ -z "$file" ]]; then
        info "Database: $(app_db_words "$app")"
        return 0
    fi
    if [[ -f "${ad}/db.sqlite.gz" ]]; then
        step "Restoring the SQLite database..."
        if app_db_sqlite_restore "$app" "${ad}/db.sqlite.gz"; then success "Database data restored"; else warn "The SQLite database could not be restored: ${file}"; fi
    elif ! app_db_sqlite_file "$app" >/dev/null && [[ "$file" == "/home/${app}/shared/"* && "$file" != *..* ]]; then
        app_mkdir "$app" "$(dirname "$file")" || true
        app_sh "$app" 'umask 027; : > "$1"' "$file" < /dev/null || true
        warn "The archive has no data of its SQLite database (--with-db): '${app}' starts with an empty one"
    fi
}

_sync_export_typed() {   # <app> <archive dir of the app> <kind> <with db> <with storage>
    local app="$1" ad="$2" kind="$3" with_db="$4" with_storage="$5" name eng d docroot sz
    name=$(vault_read apps.json | jq -r --arg a "$app" '.[$a].databases[0].name // empty')
    eng=$(vault_read apps.json | jq -r --arg a "$app" '.[$a].databases[0].engine // empty')
    if [[ "$with_db" == "true" && -n "$name" ]]; then
        step "  Database dump (${name})..."
        eng=$(db_normalize_engine "${eng:-mariadb}" 2>/dev/null || echo "mariadb")
        echo "$eng" > "${ad}/db.engine"; echo "$name" > "${ad}/db.name"
        if db_engine_is_installed "$eng" && db_dump_database "$eng" "$name" "${ad}/db.sql.gz"; then
            sz=$(du -h "${ad}/db.sql.gz" | cut -f1)
            success "  Database (${eng}, ${sz})"
        else
            warn "  Database dump failed (skipping)"
            rm -f "${ad}/db.sql.gz"
        fi
    fi
    if [[ "$kind" == "wordpress" ]]; then
        # Cipi's wp-config.php with what was added to it by hand (and the
        # object cache's lines): read as the app, like the .env.
        _sync_export_copy "$app" "/home/${app}/shared/wp-config.php" "${ad}/wp-config.php"
    fi
    if [[ "$with_storage" == "true" ]]; then
        docroot=$(app_get "$app" docroot)
        while IFS= read -r d; do
            [[ -n "$d" && -d "/home/${app}/shared/${d}" ]] || continue
            step "  Shared ${d}..."
            if app_as "$app" tar -czf - -C "/home/${app}/shared" "$d" > "${ad}/shared.tar.gz" 2>/dev/null < /dev/null; then
                sz=$(du -h "${ad}/shared.tar.gz" | cut -f1)
                success "  ${d} (${sz})"
            else
                warn "  ${d} could not be archived (skipping)"
                rm -f "${ad}/shared.tar.gz"
            fi
        done < <(_sync_typed_shared_dirs "$kind" "$docroot")
    fi
    return 0
}

# ── A custom app ─────────────────────────────────────────────
#
# cipi app create --custom: its site is ~/htdocs, and its databases are the
# ones linked to it (or named after it). Neither was in an archive, with
# --with-db and --with-storage too, and nothing said so: on the other server
# the domain answered 404 next to IMPORT COMPLETE, and who turned the old
# server off then lost the site (#680).
#
#   files.tar.gz        ~/htdocs and ~/shared as they are, with --with-storage
#   databases.tsv       engine, name, user, and how the user signs in: the
#                       hash, since the password is in the app's own files and
#                       nowhere else. With it the site connects as it is
#   databases/<n>.sql.gz  the data, line by line of the list, with --with-db

_sync_is_custom() {   # <entry json>
    [[ "$(jq -r 'if ((.custom // false) | tostring) == "true" and (.framework // "") == "" and (.runtime // "") != "node" then "yes" else "no" end' <<< "${1:-{\}}" 2>/dev/null || true)" == "yes" ]]
}

# "<engine>\t<name>" per line: the databases linked to the app, and one named
# after it that is linked to no other (made before the links, or by hand).
_sync_custom_databases() {   # <app>
    local app="$1" eng linked
    linked=$(vault_read apps.json | jq -r --arg a "$app" '(.[$a].databases // [])[] | "\(.engine // "mariadb")\t\(.name)"' 2>/dev/null) || linked=""
    [[ -z "$linked" ]] || printf '%s\n' "$linked"
    for eng in mariadb pgsql; do
        grep -qxF "${eng}"$'\t'"${app}" <<< "$linked" && continue
        db_engine_is_installed "$eng" 2>/dev/null && db_database_exists "$eng" "$app" 2>/dev/null || continue
        [[ -z "$(db_linked_app "$eng" "$app")" ]] && printf '%s\t%s\n' "$eng" "$app"
    done
    return 0
}

_sync_export_custom() {   # <app> <archive dir of the app> <with db> <with storage>
    local app="$1" ad="$2" with_db="$3" with_storage="$4" eng name user auth n=0 sz repo names=() dirs=() d
    repo=$(app_get "$app" repository)
    # shellcheck source=/dev/null
    declare -f db_user_auth_get >/dev/null 2>&1 || source "${CIPI_LIB}/db.sh"
    : > "${ad}/databases.tsv"
    while IFS=$'\t' read -r eng name; do
        [[ -n "$name" ]] && validate_db_name "$name" || continue
        if _db_on_rds "$eng" "$name" >/dev/null; then
            warn "  Database ${name}: on Amazon RDS, which only this server reaches — it is not in the archive"
            _SYNC_MISSING+=("${app}: the database ${name}, on Amazon RDS")
            continue
        fi
        n=$((n + 1)); names+=("$name")
        user=$(_db_meta_user "$eng" "$name") || user=""
        [[ -n "$user" && "$user" != null ]] || user="$name"
        auth=$(db_user_auth_get "$eng" "$user" 2>/dev/null) || auth=$'\t'
        printf '%s\t%s\t%s\t%s\n' "$eng" "$name" "$user" "$auth" >> "${ad}/databases.tsv"
        [[ "$with_db" == "true" ]] || continue
        step "  Database dump (${name})..."
        mkdir -p "${ad}/databases"
        if db_engine_is_installed "$eng" && db_dump_database "$eng" "$name" "${ad}/databases/${n}.sql.gz"; then
            sz=$(du -h "${ad}/databases/${n}.sql.gz" | cut -f1)
            success "  Database ${name} (${eng}, ${sz})"
        else
            warn "  Database dump failed (skipping)"
            rm -f "${ad}/databases/${n}.sql.gz"
            _SYNC_MISSING+=("${app}: the data of its database ${name}, which could not be dumped")
        fi
    done < <(_sync_custom_databases "$app")
    if [[ "$with_db" != "true" && ${#names[@]} -gt 0 ]]; then
        _SYNC_MISSING+=("${app}: the data of its database $(printf '%s\n' "${names[@]}" | paste -sd, - | sed 's/,/, /g') (--with-db)")
    fi

    if [[ "$with_storage" == "true" ]]; then
        for d in htdocs shared; do [[ -d "/home/${app}/${d}" && ! -L "/home/${app}/${d}" ]] && dirs+=("$d"); done
        (( ${#dirs[@]} )) || return 0
        step "  Files (${dirs[*]})..."
        # shared/storage has an archive of its own, below.
        if app_as "$app" tar -czf - --exclude=shared/storage -C "/home/${app}" "${dirs[@]}" > "${ad}/files.tar.gz" 2>/dev/null < /dev/null; then
            sz=$(du -h "${ad}/files.tar.gz" | cut -f1)
            success "  Files (${sz})"
        else
            warn "  Files could not be archived (skipping)"
            rm -f "${ad}/files.tar.gz"
            _SYNC_MISSING+=("${app}: its files, ~/htdocs, which could not be read whole by its own user")
        fi
    elif [[ -z "$repo" ]]; then
        _SYNC_MISSING+=("${app}: its files. It has no repository, so ~/htdocs is the only copy (--with-storage)")
    else
        info "  Files: the repository has them. What is in ~/htdocs and not in it goes with --with-storage"
    fi
    return 0
}

# The databases of the archive on this server: under the same name and user,
# with the password the app's files have. One that is here already, and is not
# this app's, is somebody else's: nothing of it is touched.
_sync_import_custom_databases() {   # <app> <archive dir of the app> <fresh: true|false>
    local app="$1" ad="$2" fresh="$3" eng name user plugin auth n=0 pass owner got=() line here made=" "
    SYNC_CUSTOM_DB_NOTES=()
    if [[ -f "${ad}/databases.tsv" ]]; then
        # Read whole first: what runs below may read its own standard input.
        mapfile -t got < "${ad}/databases.tsv"
    else
        # An archive of 6.3.1 or earlier: the links of the entry, no more.
        while IFS= read -r name; do
            [[ -n "$name" ]] && _SYNC_MISSING+=("${app}: its database ${name}. The archive was made by a Cipi before 6.4.0, which left it out")
        done < <(vault_read apps.json | jq -r --arg a "$app" '(.[$a].databases // [])[].name' 2>/dev/null || true)
    fi
    # The links say what is here: made again, one by one.
    [[ "$fresh" != "true" ]] || app_unset "$app" databases
    for line in ${got[@]+"${got[@]}"}; do
        n=$((n + 1))
        # Not one read on tabs: an empty field (no hash) would be lost.
        eng="${line%%$'\t'*}"; line="${line#*$'\t'}"; name="${line%%$'\t'*}"; line="${line#*$'\t'}"
        user="${line%%$'\t'*}"; line="${line#*$'\t'}"; plugin="${line%%$'\t'*}"; auth="${line#*$'\t'}"
        [[ "$eng" == mariadb || "$eng" == pgsql ]] && validate_db_name "$name" && validate_db_name "$user" || { warn "A database of '${app}' in the archive has no name Cipi takes — left out"; continue; }
        if ! db_engine_is_installed "$eng"; then
            warn "'${name}' needs $(db_engine_label "$eng"), which is not installed here: cipi db install ${eng}"
            _SYNC_MISSING+=("${app}: its database ${name}. $(db_engine_label "$eng") is not on this server")
            continue
        fi
        here=false
        if db_database_exists "$eng" "$name"; then
            owner=$(db_linked_app "$eng" "$name")
            if [[ "$fresh" == "true" || ( "$owner" != "$app" && "$name" != "$app" ) ]]; then
                warn "There is a database '${name}' on this server already${owner:+, of '${owner}'} — not touched"
                _SYNC_MISSING+=("${app}: its database ${name}. This server has another with that name")
                continue
            fi
            here=true
        elif [[ "$made" != *" ${eng}:${user} "* ]] && _sync_db_user_taken "$eng" "$user"; then
            # Made with a user that is here, it would change that user's password.
            warn "There is a database user '${user}' on this server already — '${name}' was not created"
            _SYNC_MISSING+=("${app}: its database ${name}. This server has another user ${user}")
            continue
        fi
        pass=""
        if [[ "$here" == false ]]; then
            step "Database ${name} ($(db_engine_label "$eng"))..."
            pass=$(generate_password 40)
            if ! db_create_database "$eng" "$name" "$user" "$pass"; then
                warn "Could not create '${name}'"
                _SYNC_MISSING+=("${app}: its database ${name}, which could not be created")
                continue
            fi
            made+="${eng}:${user} "
            _db_meta_set "$eng" "$name" "$user"
            success "Database ${name}"
        fi
        _db_link_set "$app" "$eng" "$name"
        # The files that came have the source's password: the user gets it. On
        # an app that was here and whose files did not come, it keeps its own.
        if [[ "$here" == false || -f "${ad}/files.tar.gz" ]]; then
            if [[ -n "$auth" ]] && db_user_auth_set "$eng" "$user" "$plugin" "$auth"; then
                SYNC_CUSTOM_DB_NOTES+=("${name}: user ${user}, the password it had")
            elif [[ -n "$pass" ]]; then
                SYNC_CUSTOM_DB_NOTES+=("${name}: user ${user}, password ${pass} — a new one: set it in the files of '${app}'")
            else
                warn "The password of '${user}' could not be carried over: if it is another here, set it in the files of '${app}'"
            fi
        fi
        if [[ -f "${ad}/databases/${n}.sql.gz" ]]; then
            step "Restoring ${name}..."
            if db_restore_database "$eng" "$name" "${ad}/databases/${n}.sql.gz"; then
                success "Data of ${name} restored"
            else
                warn "The data of '${name}' could not be restored"
                _SYNC_MISSING+=("${app}: the data of its database ${name}, which could not be restored")
            fi
        elif [[ "$here" == false ]]; then
            warn "The archive has no data of '${name}' (--with-db): it starts empty"
            _SYNC_MISSING+=("${app}: the data of its database ${name}, which was exported without --with-db")
        fi
    done
    return 0
}

_sync_db_user_taken() {   # <engine> <user>
    case "$1" in
        mariadb) [[ "$(_db_mariadb_exec -N -B -e "SELECT COUNT(*) FROM mysql.user WHERE User='${2}'" 2>/dev/null < /dev/null)" =~ ^[1-9] ]] ;;
        pgsql)   [[ "$(_db_pgsql_exec -tAc "SELECT COUNT(*) FROM pg_roles WHERE rolname='${2}'" 2>/dev/null < /dev/null)" =~ ^[[:space:]]*[1-9] ]] ;;
        *) return 1 ;;
    esac
}

# ~/htdocs and ~/shared, unpacked by the app's user. Without them a new app
# has Cipi's Coming soon page, as `cipi app create --custom` gives it, and the
# import says what is missing.
_sync_import_custom_files() {   # <app> <archive dir of the app> <fresh: true|false>
    local app="$1" ad="$2" fresh="$3" home="/home/${1}"
    if [[ -f "${ad}/files.tar.gz" ]]; then
        step "Files..."
        if app_as "$app" tar -xzpf - -C "$home" < "${ad}/files.tar.gz" 2>/dev/null; then
            success "Files restored ($(du -sh "${home}/htdocs" 2>/dev/null | cut -f1))"
        else
            warn "The files could not be restored whole"
            _SYNC_MISSING+=("${app}: some of its files, which could not be unpacked")
        fi
        return 0
    fi
    [[ "$fresh" == "true" ]] || return 0
    # With a repository the first deploy makes htdocs.
    [[ -z "$(app_get "$app" repository)" ]] || return 0
    _app_coming_soon_install "$home" "$(app_get "$app" docroot)" "$(app_get "$app" domain)" && chown -h -R "${app}:${app}" "${home}/htdocs" || true
    warn "The archive has no files of '${app}', and it has no repository: its domain shows the Coming soon page"
    _SYNC_MISSING+=("${app}: its files. It has no repository: copy ~/htdocs from the old server before you turn it off")
}

_sync_missing_print() {   # <what to do, last line>
    (( ${#_SYNC_MISSING[@]} )) || return 0
    echo ""
    echo -e "  ${YELLOW}${BOLD}NOT IN IT:${NC}"
    printf '    %s\n' "${_SYNC_MISSING[@]}"
    [[ -z "${1:-}" ]] || echo -e "  ${DIM}${1}${NC}"
}

# The source's .env with the lines that belong to this server put back: for
# each KEY, the line of <local env> replaces the one of <source env> (or is
# added). A key this server does not have leaves the source's line alone.
_sync_env_overlay() {   # <source env file> <local env file> KEY…
    local src="$1" cur="$2" k line out
    shift 2
    out=$(cat "$src")
    for k in "$@"; do
        line=$(grep -m1 -E "^${k}=" "$cur" 2>/dev/null || true)
        [[ -n "$line" ]] || continue
        if grep -qE "^${k}=" <<< "$out"; then
            out=$(awk -v k="$k" -v l="$line" 'index($0, k "=") == 1 && !done { print l; done = 1; next } { print }' <<< "$out")
        else
            out+=$'\n'"$line"
        fi
    done
    printf '%s\n' "$out"
}

# The keys of the .env that name what this server made: the database and,
# for Symfony, the Valkey instance.
_sync_typed_env_keys() {   # <kind>
    case "$1" in
        wordpress) echo "DB_NAME DB_USER DB_PASSWORD DB_HOST" ;;
        symfony)   echo "DATABASE_URL REDIS_HOST REDIS_PASSWORD REDIS_PORT" ;;
        rust|go)   echo "DATABASE_URL" ;;
    esac
}

# What the archive holds for the app, put over the app as it is here: after
# `app_create` on an import, and on an app that already exists (an update).
_sync_typed_overlay() {   # <app> <archive dir of the app> <sync dir> <kind> <fresh: true|false>
    local app="$1" ad="$2" dir="$3" kind="$4" fresh="$5" home="/home/${1}"
    local src cur merged php_ver domain f name eng

    # 1. The deploy key the repository already knows (a new app only).
    if [[ "$fresh" == "true" && -f "${ad}/ssh/id_ed25519" ]]; then
        step "SSH keys..."
        for f in id_ed25519 id_ed25519.pub known_hosts config authorized_keys; do
            [[ -f "${ad}/ssh/${f}" ]] && install -m 600 -o "$app" -g "$app" "${ad}/ssh/${f}" "${home}/.ssh/${f}"
        done
        ssh-keyscan -H localhost 127.0.0.1 2>/dev/null >> "${home}/.ssh/known_hosts" || true
        success "SSH keys (restored from source)"
    fi
    [[ "$fresh" == "true" ]] && _sync_git_credentials "$app" "$ad"

    # 2. .env: the source's, with this server's database (and Valkey) in it.
    if [[ -f "${ad}/env" && -f "${home}/shared/.env" ]]; then
        step ".env..."
        # Read whole before it is written: the file that is read for this
        # server's lines is the one that is replaced.
        local env_new="" env_keys; env_keys=$(_sync_typed_env_keys "$kind")
        # A new app whose database is not on the source server either: there is
        # none here to put in its place, its .env has the right one.
        [[ "$fresh" == "true" && -n "$(jq -r --arg a "$app" '.[$a].db_at // empty' "${dir}/config/apps.json")" ]] \
            && env_keys=$(tr ' ' '\n' <<< "$env_keys" | { grep -vE '^(DB_|DATABASE_)' || true; })
        # shellcheck disable=SC2086
        env_new=$(_sync_env_overlay "${ad}/env" "${home}/shared/.env" $env_keys)
        if [[ -n "$env_new" ]] && printf '%s\n' "$env_new" | app_write "$app" "${home}/shared/.env" 640; then
            success ".env (from source, this server's database kept)"
        else
            warn ".env could not be written — it is the one this server made"
        fi
    fi
    # auth.json, before the recipe is written again: it links the one that is there.
    if [[ -f "${ad}/auth.json" ]]; then
        app_write "$app" "${home}/shared/auth.json" 640 < "${ad}/auth.json" && success "auth.json" || warn "auth.json could not be restored: cipi auth create ${app}"
    fi

    # 3. The database's data.
    name=$(vault_read apps.json | jq -r --arg a "$app" '.[$a].databases[0].name // empty')
    eng=$(vault_read apps.json | jq -r --arg a "$app" '.[$a].databases[0].engine // empty')
    if [[ -f "${ad}/db.sql.gz" ]]; then
        if [[ -z "$name" ]]; then
            warn "The archive has a database dump and '${app}' has no database here — not restored"
        else
            step "Restoring database (${name})..."
            eng=$(db_normalize_engine "${eng:-mariadb}" 2>/dev/null || echo "mariadb")
            if db_engine_is_installed "$eng" && db_restore_database "$eng" "$name" "${ad}/db.sql.gz"; then
                success "Database data restored"
            else
                warn "Database restore had issues"
            fi
        fi
    fi

    # 4. shared/: WordPress's uploads, a Laravel Rust or Laravel Go app's
    # storage, Acorn's storage of a Radicle app (the only WordPress app with a
    # shared/storage), and Cipi's wp-config.php as it was. Unpacked by the
    # app's user.
    if [[ -f "${ad}/shared.tar.gz" ]]; then
        step "Shared files..."
        app_as "$app" tar -xzpf - -C "${home}/shared/" < "${ad}/shared.tar.gz" 2>/dev/null \
            && success "Shared files restored" || warn "Shared files could not be restored"
    fi
    if [[ -f "${ad}/storage.tar.gz" && ( "$kind" == "rust" || "$kind" == "go" ) ]] \
        || [[ -f "${ad}/storage.tar.gz" && "$kind" == "wordpress" && -d "${home}/shared/storage" ]]; then
        step "Storage..."
        _sync_import_storage "$app" "${ad}/storage.tar.gz" && success "Storage restored" || warn "Storage could not be restored"
    fi
    _sync_import_extra_shared "$app" "$ad"
    if [[ -f "${ad}/wp-config.php" && "$kind" == "wordpress" && -f "${home}/shared/wp-config.php" ]]; then
        app_write "$app" "${home}/shared/wp-config.php" 640 < "${ad}/wp-config.php" || warn "wp-config.php could not be restored"
    fi

    # 5. apps.json: the source's entry — aliases, deploy settings, the
    # webhook secret the Git provider signs with, the options of the type —
    # with what this server owns kept as it is here: ports, the database
    # link, the Valkey instance, the PHP version, what the Git provider gave
    # this server. Reverb is turned on again by hand (its port is a local one).
    src=$(jq -c --arg a "$app" '.[$a]' "${dir}/config/apps.json")
    cur=$(vault_read apps.json | jq -c --arg a "$app" '.[$a]')
    merged=$(jq -n --argjson src "$src" --argjson cur "$cur" --arg fresh "$fresh" '
        ["node_ports", "go_ssr_port", "valkey_port", "databases", "php", "created_at", "git_provider", "git_deploy_key_id", "git_webhook_id"] as $own
        | ($src + ($cur | with_entries(select(.key as $k | $own | index($k)))))
        # Where the database is: of a new app the source says it, of one that is here this server.
        | if $fresh == "true" then . elif ($cur | has("db_at")) then .db_at = $cur.db_at else del(.db_at) end
        | del(.reverb, .reverb_port, .reverb_prev_broadcast, .serverless)
        | if ($cur | has("go_ssr_port")) then . else del(.go_ssr_port) end
        | if ($cur | has("valkey_port")) then . else del(.valkey_port) end
        | if ($cur | has("databases")) then . else del(.databases) end')
    [[ -n "$merged" ]] || { warn "The settings of '${app}' could not be merged — it keeps the ones of a new app"; merged="$cur"; }
    # One app of a server can have Inertia SSR (lib/rust.sh).
    if [[ "$kind" == "rust" && "$(jq -r '.rust_ssr // false' <<< "$merged")" == "true" ]]; then
        local holder; holder=$(rust_ssr_holder "$app")
        if [[ -n "$holder" ]]; then
            warn "Inertia SSR is on for '${holder}' here: '${app}' arrives with it off"
            merged=$(jq -c '.rust_ssr = false' <<< "$merged")
        fi
    fi
    app_save "$app" "$merged"
    # SQLite's data, once .env and the shared files are the ones it will run with.
    if [[ -n "$(app_get "$app" db_at)" ]]; then _sync_import_elsewhere "$app" "$ad"; fi
    # A Laravel Go app's SSR server has a port of its own, and the one it had
    # was the source's: a port of this server, and its address in .env.
    if [[ "$kind" == "go" && "$(jq -r '.go_ssr // false' <<< "$merged")" == "true" ]]; then
        local go_port
        if go_port=$(go_ssr_port_ensure "$app"); then
            [[ -f "${home}/shared/.env" ]] && _env_set_or_add "${home}/shared/.env" INERTIA_SSR_URL "$(go_ssr_url "$go_port")"
        else
            warn "No free port for Inertia SSR here: '${app}' arrives with it off"
            app_set_json "$app" go_ssr false
            [[ -f "${home}/shared/.env" ]] && _env_set_or_add "${home}/shared/.env" INERTIA_SSR false
        fi
    fi
    if [[ "$(jq -r '.reverb // empty' <<< "$src")" == "true" ]]; then
        warn "Reverb was on for '${app}': here, cipi app reverb enable ${app}"
    fi
    # Lambda's functions, roles and network belong to the source server.
    if [[ -n "$(jq -r '.serverless.mode // empty' <<< "$src")" ]]; then
        warn "'${app}' ran on Lambda too on the source server: here, sudo cipi serverless enable ${app} (and disable it there)"
    fi
    php_ver=$(app_get "$app" php); domain=$(app_get "$app" domain)

    # 6. What is written from the entry, written again.
    step "Configuration..."
    case "$kind" in
        rust)
            _node_state_write "$app"
            _node_webhook_config "$app"
            rust_crontab_write "$app" "$php_ver" ;;
        go)
            _node_state_write "$app"
            _node_webhook_config "$app"
            go_crontab_write "$app" "$php_ver" ;;
        *)
            fw_webhook_config "$app"
            fw_crontab_write "$app" "$kind" "$php_ver" "$(app_get "$app" docroot)" ;;
    esac
    [[ -n "$(app_get "$app" node_build)" ]] && _sync_node_build_script "$app"
    _create_deployer_config_for_app "$app"
    _create_nginx_vhost "$app" "$domain" "$php_ver"
    reload_nginx || true
    _reapply_ssl_if_present "$app" 2>/dev/null || true
    success "Configuration (webhook, crontab, recipe, vhost)"

    # 7. Symfony's Messenger workers, as they were.
    if [[ "$kind" == "symfony" && -s "${ad}/supervisor.conf" ]] && grep -q '^\[program:' "${ad}/supervisor.conf"; then
        step "Workers..."
        app_log_dir_ensure "$app" || true
        sed -e "s|/usr/bin/php[0-9]\.[0-9]|/usr/bin/php${php_ver}|g" "${ad}/supervisor.conf" > "/etc/supervisor/conf.d/${app}.conf"
        _sync_supervisor_log_links "$app"
        reload_supervisor || true
        success "Workers (restored)"
    fi

    # 8. A WordPress object cache names the instance of the server it left.
    if [[ "$kind" == "wordpress" && -f "${CIPI_LIB}/object-cache.sh" ]] \
       && [[ "$(vault_read apps.json | jq -r --arg a "$app" '.[$a].object_cache.enabled // false | tostring')" == "true" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/object-cache.sh"
        ocache_sync_adopt "$app" || true
    fi
    return 0
}

_sync_typed_libs() {   # <kind>
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/frameworks.sh"
    if [[ "$1" == "rust" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/node.sh"; source "${CIPI_LIB}/rust.sh"
    fi
    if [[ "$1" == "go" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/node.sh"; source "${CIPI_LIB}/go.sh"
    fi
}

_sync_typed_deploy() {   # <app>
    local app="$1" home="/home/${1}" php_ver
    php_ver=$(app_get "$app" php)
    step "Deploying..."
    if CIPI_DEPLOY_TRIGGER=sync sudo -u "$app" bash -c "cd ${home} && /usr/bin/php${php_ver} /usr/local/bin/dep deploy -f ${home}/.deployer/deploy.php" 2>&1; then
        success "Deploy completed"
    else
        warn "Deploy failed — run manually: cipi deploy ${app}"
    fi
}

# The flags of `cipi app create` an entry of apps.json stands for.
_sync_typed_create_args() {   # <entry json> <kind> <domain> <repository> <branch> <php>
    local e="$1" kind="$2" v
    printf '%s\n' "--user=$(jq -r '.user // empty' <<< "$e")" "--domain=$3" "--repository=$4" "--branch=$5" "--php=$6"
    v=$(jq -r '.env // empty' <<< "$e");     [[ -n "$v" ]] && printf '%s\n' "--env=${v}"
    v=$(jq -r '.docroot // empty' <<< "$e"); [[ -n "$v" && "$kind" != "rust" && "$kind" != "go" ]] && printf '%s\n' "--docroot=${v}"
    v=$(jq -r '.databases[0].name // empty' <<< "$e")
    if [[ -n "$v" ]]; then
        printf '%s\n' "--db=${v}" "--engine=$(jq -r '.databases[0].engine // "mariadb"' <<< "$e")"
    else
        printf '%s\n' "--no-db"
    fi
    case "$kind" in
        wordpress|symfony)
            printf '%s\n' "--${kind}"
            v=$(jq -r '.node_build // empty' <<< "$e"); [[ -n "$v" ]] && printf '%s\n' "--node-build=${v}" ;;
        rust)
            printf '%s\n' "--rust"
            [[ "$(jq -r '.rust_queue // false' <<< "$e")" == "true" ]] || printf '%s\n' "--no-queue"
            [[ "$(jq -r '.rust_scheduler // false' <<< "$e")" == "true" ]] || printf '%s\n' "--no-scheduler"
            v=$(jq -r '.node_version // empty' <<< "$e"); [[ "$v" =~ ^[0-9]{2}$ ]] && printf '%s\n' "--node-version=${v}"
            v=$(jq -r '.node_build // empty' <<< "$e");   [[ -n "$v" ]] && printf '%s\n' "--build=${v}"
            v=$(jq -r '.node_health // empty' <<< "$e");  [[ -n "$v" ]] && printf '%s\n' "--health-path=${v}" ;;
        go)
            printf '%s\n' "--go"
            [[ "$(jq -r '.go_queue // false' <<< "$e")" == "true" ]] || printf '%s\n' "--no-queue"
            [[ "$(jq -r '.go_scheduler // false' <<< "$e")" == "true" ]] || printf '%s\n' "--no-scheduler"
            [[ "$(jq -r '.go_ssr // false' <<< "$e")" == "true" ]] && printf '%s\n' "--ssr"
            v=$(jq -r '.go_main // empty' <<< "$e"); [[ "$v" =~ ^\./[A-Za-z0-9_][A-Za-z0-9_./-]{0,127}$ && "$v" != *..* ]] && printf '%s\n' "--go-main=${v}"
            v=$(jq -r '.node_version // empty' <<< "$e"); [[ "$v" =~ ^[0-9]{2}$ ]] && printf '%s\n' "--node-version=${v}"
            v=$(jq -r '.node_build // empty' <<< "$e");   [[ -n "$v" ]] && printf '%s\n' "--build=${v}"
            v=$(jq -r '.node_health // empty' <<< "$e");  [[ -n "$v" ]] && printf '%s\n' "--health-path=${v}" ;;
    esac
    v=$(jq -r '.shared_dirs // empty' <<< "$e"); [[ -n "$v" ]] && printf '%s\n' "--shared-dirs=${v}"
    return 0
}

_sync_create_typed_app() {   # <app> <archive dir of the app> <sync dir> <kind> <php> <domain> <branch> <repository> <run deploy>
    local app="$1" ad="$2" dir="$3" kind="$4" php_ver="$5" domain="$6" branch="$7" repository="$8" run_deploy="$9"
    local src eng label="$4"
    [[ "$kind" == "rust" ]] && label="Laravel Rust"
    [[ "$kind" == "go" ]] && label="Laravel Go"
    src=$(jq -c --arg a "$app" '.[$a] + {user: $a}' "${dir}/config/apps.json")
    if [[ -z "$repository" || "$repository" == "null" ]]; then
        warn "'${app}' (${label}) has no repository in the archive — not created"
        return 0
    fi
    eng=$(jq -r '.databases[0].engine // empty' <<< "$src")
    if [[ -n "$eng" ]] && ! db_engine_is_installed "$(db_normalize_engine "$eng" 2>/dev/null || echo mariadb)"; then
        error "App '${app}' requires ${eng} but it is not installed. Run: cipi db install ${eng}"
        return 1
    fi
    echo -e "\n${BOLD}Creating '${app}' (${label})...${NC}"
    echo "────────────────────────────────────────────────"
    local -a args=()
    mapfile -t args < <(_sync_typed_create_args "$src" "$kind" "$domain" "$repository" "$branch" "$php_ver")
    # The same create an operator runs — as a command of its own, so that it
    # stops at its first failure as it does from a shell — with no terminal
    # to ask at.
    if ! "${CIPI_BIN:-/usr/local/bin/cipi}" app create "${args[@]}" < /dev/null; then
        error "'${app}' could not be created (cipi app create ${args[*]})"
        return 1
    fi
    app_exists "$app" || { error "'${app}' was not created"; return 1; }
    _sync_typed_libs "$kind"
    _sync_typed_overlay "$app" "$ad" "$dir" "$kind" true
    [[ "$run_deploy" == "true" ]] && _sync_typed_deploy "$app"
    echo ""
    echo -e "  ${GREEN}${BOLD}✓ '${app}' created${NC}  ${DIM}(its SSH and database passwords are in the summary above: save them)${NC}"
    return 0
}

_sync_update_typed_app() {   # <app> <archive dir of the app> <sync dir> <kind> <run deploy>
    local app="$1" ad="$2" dir="$3" kind="$4" run_deploy="$5" label="$4" src_kind
    [[ "$kind" == "rust" ]] && label="Laravel Rust"
    [[ "$kind" == "go" ]] && label="Laravel Go"
    src_kind=$(_sync_typed_kind "$(jq -c --arg a "$app" '.[$a]' "${dir}/config/apps.json")")
    if [[ "$src_kind" != "$kind" ]]; then
        warn "'${app}' is a ${label} app here and not in the archive — skipped"
        return 0
    fi
    echo -e "\n${BOLD}Updating '${app}' (${label})...${NC}"
    echo "────────────────────────────────────────────────"
    local src_php; src_php=$(jq -r --arg a "$app" '.[$a].php // empty' "${dir}/config/apps.json")
    if [[ -n "$src_php" && "$src_php" != "$(app_get "$app" php)" ]]; then
        warn "PHP is $(app_get "$app" php) here and ${src_php} in the archive: left as it is (cipi app edit ${app} --php=${src_php})"
    fi
    _sync_typed_libs "$kind"
    _sync_typed_overlay "$app" "$ad" "$dir" "$kind" false
    [[ "$run_deploy" == "true" ]] && _sync_typed_deploy "$app"
    echo ""
    echo -e "  ${GREEN}${BOLD}✓ '${app}' updated${NC}"
    return 0
}

_sync_export() {
    parse_args "$@"

    local with_db="${ARG_with_db:-false}"
    local with_storage="${ARG_with_storage:-false}"
    local output="${ARG_output:-}"
    local passphrase="${ARG_passphrase:-}"
    local internal_push="${ARG_internal_push:-false}"
    local ts; ts=$(date +%Y%m%d_%H%M%S)
    local hostname; hostname=$(hostname 2>/dev/null || echo "unknown")
    local archive="${output:-/tmp/cipi-sync-${hostname}-${ts}.tar.gz}"

    # Collect app names: positional args (excluding --flags)
    local -a apps=()
    for arg in "$@"; do
        [[ "$arg" == --* ]] && continue
        apps+=("$arg")
    done

    # If no apps specified, export all
    if [[ ${#apps[@]} -eq 0 ]]; then
        local _aj; _aj=$(vault_read apps.json)
        if [[ $(echo "$_aj" | jq 'length') -eq 0 ]]; then
            error "No apps found"; exit 1
        fi
        mapfile -t apps < <(echo "$_aj" | jq -r 'keys[]')
    fi

    # Validate all requested apps exist
    for a in "${apps[@]}"; do
        app_exists "$a" || { error "App '$a' not found"; exit 1; }
    done

    # Where the archive goes, before anything is asked for or staged. An
    # --output in a folder that is not there made openssl fail at the very
    # end, after the dumps: "Stopped unexpectedly", and the staging directory
    # left in /tmp. --output=/root/backups/x.tar.gz.enc gave
    # x.tar.gz.enc.tar.gz.enc: the name may end in .tar.gz.enc, .tar.gz or
    # neither, and the archive is <name>.tar.gz.enc. A folder (that exists)
    # gets the archive under its usual name.
    if [[ -n "$output" ]]; then
        [[ "$output" != "true" ]] || { error "--output takes a path: --output=/root/backups/shop.tar.gz.enc, or a folder"; exit 1; }
        [[ -d "$output" ]] && archive="${output%/}/cipi-sync-${hostname}-${ts}.tar.gz"
        local outdir; outdir=$(dirname -- "$archive")
        [[ -d "$outdir" ]] || { error "--output: there is no folder ${outdir}"; exit 1; }
        [[ -w "$outdir" ]] || { error "--output: ${outdir} is not writable"; exit 1; }
    fi
    archive="${archive%.enc}"; archive="${archive%.tar.gz}.tar.gz"
    [[ ! -d "${archive}.enc" ]] || { error "--output: ${archive}.enc is a folder"; exit 1; }

    # The passphrase, before anything is staged or dumped: given
    # (--passphrase=…), one line on standard input (--passphrase-stdin, as
    # `cipi sync import` takes it: a flag is in the process list and in the
    # line sudo writes to auth.log), or asked for at a terminal. It was asked
    # for last: with nobody to ask — a script, a cron, ssh without -t — the
    # prompt failed once every .env had been staged and the databases dumped,
    # as "Stopped unexpectedly", and the staging directory stayed in /tmp.
    if [[ "${ARG_passphrase_stdin:-}" == "true" ]]; then
        [[ -z "$passphrase" ]] || { error "--passphrase-stdin and --passphrase= are one or the other"; exit 1; }
        IFS= read -r passphrase || true
        [[ -n "$passphrase" ]] || { error "--passphrase-stdin: no passphrase on standard input"; exit 1; }
    elif [[ -z "$passphrase" ]]; then
        [[ -t 0 ]] || { error "No terminal to ask for the passphrase: --passphrase=… or --passphrase-stdin (at least 8 characters)"; exit 1; }
        local passphrase2=""
        while true; do
            read -rsp "  Enter passphrase to encrypt the archive: " passphrase || { echo; error "No passphrase given"; exit 1; }
            echo
            [[ ${#passphrase} -ge 8 ]] && break
            warn "Passphrase must be at least 8 characters"
        done
        read -rsp "  Confirm passphrase: " passphrase2 || true
        echo
        [[ "$passphrase" == "$passphrase2" ]] || { error "Passphrases do not match"; exit 1; }
    fi
    [[ ${#passphrase} -ge 8 ]] || { error "Passphrase must be at least 8 characters"; exit 1; }

    _SYNC_MISSING=()
    info "Exporting ${#apps[@]} app(s): ${apps[*]}"
    [[ "$with_db" == "true" ]] && info "Including database dumps"
    [[ "$with_storage" == "true" ]] && info "Including shared storage"
    echo ""

    # Staged in a private directory. It was /tmp/cipi-sync-<time>, world-readable,
    # for as long as the export ran: every app's .env, the decrypted apps.json,
    # databases.json, smtp.json and the database dumps, open to any local user
    # (5.9.0). The archive keeps its top-level name, cipi-sync-<time>.
    local work tmp
    work=$(mktemp -d /tmp/cipi-sync.XXXXXXXXXX) && [[ -n "$work" && -d "$work" ]] || { error "Cannot create a temporary directory under /tmp"; exit 1; }
    chmod 700 "$work"
    tmp="${work}/cipi-sync-${ts}"
    mkdir -p "${tmp}/config" "${tmp}/apps"

    # 1. Filter apps.json to only included apps (decrypt for export)
    step "Config files..."
    local apps_filter; apps_filter=$(printf '%s\n' "${apps[@]}" | jq -R . | jq -s .)
    vault_read apps.json | jq --argjson sel "$apps_filter" \
        'with_entries(select(.key as $k | $sel | index($k) != null))' \
        > "${tmp}/config/apps.json"

    # databases.json: include app DBs + standalone DBs that match app names
    [[ -f "${CIPI_CONFIG}/databases.json" ]] && vault_read databases.json > "${tmp}/config/databases.json"

    # Optional configs (decrypt for export)
    [[ -f "${CIPI_CONFIG}/backup.json" ]] && vault_read backup.json > "${tmp}/config/backup.json"
    [[ -f "${CIPI_CONFIG}/api.json" ]]    && vault_read api.json    > "${tmp}/config/api.json"
    [[ -f "${CIPI_CONFIG}/smtp.json" ]]   && vault_read smtp.json   > "${tmp}/config/smtp.json"
    [[ -f "${CIPI_CONFIG}/version" ]]     && cp "${CIPI_CONFIG}/version" "${tmp}/config/version"
    success "Config files"

    # 2. Per-app data
    if [[ "$with_db" == "true" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/db.sh"
    fi

    for app in "${apps[@]}"; do
        local ad="${tmp}/apps/${app}"
        mkdir -p "${ad}/ssh"
        step "Exporting '${app}'..."

        # The app's files are read as the app's user (app_as in common.sh).
        # As root, cp followed a symlink in place of .env, auth.json or a key,
        # and tar -C went wherever `shared` led: the archive — which becomes
        # the app's own files on the server that imports it — carried
        # whatever they pointed at.

        # .env
        _sync_export_copy "$app" "/home/${app}/shared/.env" "${ad}/env"

        # auth.json
        _sync_export_copy "$app" "/home/${app}/shared/auth.json" "${ad}/auth.json"

        # Deployer config
        _sync_export_copy "$app" "/home/${app}/.deployer/deploy.php" "${ad}/deploy.php"

        # SSH keys
        for f in id_ed25519 id_ed25519.pub known_hosts config authorized_keys; do
            _sync_export_copy "$app" "/home/${app}/.ssh/${f}" "${ad}/ssh/${f}"
        done
        _sync_export_copy "$app" "/home/${app}/.cipi/git-credentials" "${ad}/git-credentials"

        # Supervisor config
        [[ -f "/etc/supervisor/conf.d/${app}.conf" ]] && cp "/etc/supervisor/conf.d/${app}.conf" "${ad}/supervisor.conf"

        # Crontab
        crontab -u "$app" -l 2>/dev/null > "${ad}/crontab" || true
        [[ ! -s "${ad}/crontab" ]] && rm -f "${ad}/crontab"

        # WordPress, Symfony, Laravel Rust and Laravel Go apps
        # (_sync_typed_kind): the database linked to the app, WordPress's
        # uploads and Cipi's wp-config.php. shared/storage — a Laravel Rust
        # app's, a Laravel Go app's — is taken below.
        local typed; typed=$(_sync_typed_kind "$(vault_read apps.json | jq -c --arg a "$app" '.[$a]')")
        if [[ -n "$typed" ]]; then
            _sync_export_typed "$app" "$ad" "$typed" "$with_db" "$with_storage"
        elif _sync_is_custom "$(vault_read apps.json | jq -c --arg a "$app" '.[$a]')"; then
            _sync_export_custom "$app" "$ad" "$with_db" "$with_storage"
        fi

        # Database dump
        if [[ -n "$(app_get "$app" db_at)" ]]; then
            _sync_export_elsewhere "$app" "$ad" "$with_db"
        elif [[ "$with_db" == "true" ]] && [[ "$(app_get "$app" custom)" != "true" ]]; then
            step "  Database dump..."
            local eng; eng=$(app_get "$app" engine); [[ -z "$eng" ]] && eng="mariadb"
            eng=$(db_normalize_engine "$eng" 2>/dev/null || echo "mariadb")
            echo "$eng" > "${ad}/db.engine"
            if db_engine_is_installed "$eng" && db_dump_database "$eng" "$app" "${ad}/db.sql.gz"; then
                local sz; sz=$(du -h "${ad}/db.sql.gz" | cut -f1)
                success "  Database (${eng}, ${sz})"
            else
                warn "  Database dump failed (skipping)"
                rm -f "${ad}/db.sql.gz"
            fi
        fi

        # Shared storage
        if [[ "$with_storage" == "true" ]]; then
            step "  Shared storage..."
            if [[ -d "/home/${app}/shared/storage" ]]; then
                if _sync_export_storage "$app" "${ad}/storage.tar.gz"; then
                    local sz; sz=$(du -h "${ad}/storage.tar.gz" | cut -f1)
                    success "  Storage (${sz})"
                else
                    warn "  Storage archive failed (skipping)"
                    rm -f "${ad}/storage.tar.gz"
                fi
            else
                info "  No storage directory"
            fi
            # The directories the app shares beyond its type (--shared-dirs).
            _sync_export_extra_shared "$app" "$ad"
        fi

        success "'${app}'"
    done

    # 3. Manifest
    local ip; ip=$(server_ip); [[ -n "$ip" ]] || ip="unknown"
    jq -n \
        --arg ver "$CIPI_VERSION" \
        --arg ts "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
        --arg host "$hostname" \
        --arg ip "$ip" \
        --argjson apps "$apps_filter" \
        --arg with_db "$with_db" \
        --arg with_storage "$with_storage" \
        '{
            cipi_version: $ver,
            exported_at: $ts,
            hostname: $host,
            ip: $ip,
            apps: $apps,
            with_db: ($with_db == "true"),
            with_storage: ($with_storage == "true")
        }' > "${tmp}/manifest.json"

    # 4. Create encrypted archive (the passphrase was settled before the export began)
    step "Creating archive..."
    archive="${archive%.tar.gz}.tar.gz.enc"
    # The passphrase goes to openssl in its environment, not on its command
    # line: `-pass pass:…` is in the process list, which every local user can
    # read for as long as the export runs — and the archive is in /tmp.
    tar -czf - -C "$work" "cipi-sync-${ts}" | \
        CIPI_SYNC_PASSPHRASE="$passphrase" openssl enc -aes-256-cbc -salt -pbkdf2 -pass env:CIPI_SYNC_PASSPHRASE -out "$archive"
    rm -rf "$work"

    local total_sz; total_sz=$(du -h "$archive" | cut -f1)
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  ${GREEN}${BOLD}EXPORT COMPLETE (encrypted)${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  File:     ${CYAN}${archive}${NC}"
    echo -e "  Size:     ${CYAN}${total_sz}${NC}"
    echo -e "  Apps:     ${CYAN}${#apps[@]}${NC} (${apps[*]})"
    echo -e "  Database: ${CYAN}${with_db}${NC}"
    echo -e "  Storage:  ${CYAN}${with_storage}${NC}"
    _sync_missing_print
    if [[ "$internal_push" != "true" ]]; then
        echo ""
        echo -e "  ${BOLD}Transfer to target server:${NC}"
        echo -e "  ${CYAN}scp -i /home/cipi/.ssh/id_ed25519 ${archive} cipi@<target>:/tmp/${NC}"
        echo -e "  ${DIM}(Run cipi sync trust on target first if needed)${NC}"
        echo ""
        echo -e "  ${BOLD}Then import:${NC}"
        echo -e "  ${CYAN}cipi sync import /tmp/$(basename "$archive")${NC}"
    fi
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    log_action "SYNC EXPORT: ${#apps[@]} apps (${apps[*]}) db=${with_db} storage=${with_storage} → ${archive}"
    cipi_notify \
        "Cipi sync export on $(hostname)" \
        "Apps were exported.\n\nServer: $(hostname)\nApps: ${apps[*]}\nArchive: ${archive}\nWith DB: ${with_db}\nWith storage: ${with_storage}\nTime: $(notify_now)" \
        sync_export
    [[ "$internal_push" == "true" ]] && _SYNC_LAST_ARCHIVE="$archive"
    return 0
}

# ── LIST (inspect archive) ────────────────────────────────────

_sync_list() {
    parse_args "$@"
    local file="" passphrase="${ARG_passphrase:-}"
    for arg in "$@"; do
        [[ "$arg" == --* ]] && continue
        [[ -z "$file" ]] && file="$arg"
    done
    [[ -z "$file" ]] && { error "Usage: cipi sync list <archive.tar.gz[.enc]> [--passphrase=...|--passphrase-stdin]"; exit 1; }
    [[ ! -f "$file" ]] && { error "File not found: $file"; exit 1; }
    # --passphrase-stdin: one line on standard input, as `cipi sync import` takes it.
    if [[ "${ARG_passphrase_stdin:-}" == "true" ]]; then
        IFS= read -r passphrase || true
        [[ -n "$passphrase" ]] || { error "--passphrase-stdin: no passphrase on standard input"; exit 1; }
    fi

    local tmp; tmp=$(mktemp -d)
    if ! tar -tzf "$file" &>/dev/null; then
        if [[ -z "$passphrase" ]]; then
            # Nobody to ask: said, not a prompt that fails as "Stopped unexpectedly".
            [[ -t 0 ]] || { error "The archive is encrypted and there is no terminal to ask for its passphrase: --passphrase=… or --passphrase-stdin"; rm -rf "$tmp"; exit 1; }
            read -rsp "Archive is encrypted. Enter passphrase: " passphrase || true
            echo
        fi
        CIPI_SYNC_PASSPHRASE="$passphrase" openssl enc -d -aes-256-cbc -pbkdf2 -pass env:CIPI_SYNC_PASSPHRASE -in "$file" 2>/dev/null \
            | tar -xzf - -C "$tmp" 2>/dev/null || { error "Decryption failed or invalid archive"; rm -rf "$tmp"; exit 1; }
    else
        tar -xzf "$file" -C "$tmp" 2>/dev/null || { error "Invalid archive"; rm -rf "$tmp"; exit 1; }
    fi

    local base; base=$(ls "$tmp" | head -1)
    local dir="${tmp}/${base}"

    [[ ! -f "${dir}/manifest.json" ]] && { error "Not a Cipi sync archive (missing manifest)"; rm -rf "$tmp"; exit 1; }

    echo ""
    echo -e "${BOLD}Cipi Sync Archive${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    local ver ts host ip with_db with_storage
    ver=$(jq -r '.cipi_version' "${dir}/manifest.json")
    ts=$(jq -r '.exported_at' "${dir}/manifest.json")
    host=$(jq -r '.hostname' "${dir}/manifest.json")
    ip=$(jq -r '.ip' "${dir}/manifest.json")
    with_db=$(jq -r '.with_db' "${dir}/manifest.json")
    with_storage=$(jq -r '.with_storage' "${dir}/manifest.json")

    printf "  %-14s ${CYAN}%s${NC}\n" "Cipi" "v${ver}"
    printf "  %-14s ${CYAN}%s${NC}\n" "Exported" "$ts"
    printf "  %-14s ${CYAN}%s${NC}\n" "Source" "${host} (${ip})"
    printf "  %-14s ${CYAN}%s${NC}\n" "Database" "$with_db"
    printf "  %-14s ${CYAN}%s${NC}\n" "Storage" "$with_storage"

    echo -e "\n  ${BOLD}Apps${NC}"
    tbl_start
    tbl_head "APP" "DOMAIN" "PHP" "DB" "STORAGE"
    local a d p has_db has_st
    while IFS=$'\t' read -r a d p; do
        [[ -n "$a" ]] || continue
        has_db="—"; has_st="—"
        [[ -f "${dir}/apps/${a}/db.sql.gz" || -f "${dir}/apps/${a}/db.sqlite.gz" || -d "${dir}/apps/${a}/databases" ]] && has_db="${GREEN}yes${NC}"
        [[ -f "${dir}/apps/${a}/storage.tar.gz" || -f "${dir}/apps/${a}/files.tar.gz" ]] && has_st="${GREEN}yes${NC}"
        tbl_row "$a" "$d" "$p" "$has_db" "$has_st"
    done < <(jq -r 'to_entries[]|"\(.key)\t\(.value.domain)\t\(.value.php)"' "${dir}/config/apps.json" 2>/dev/null)
    tbl_print

    if [[ -f "${dir}/config/databases.json" ]] && [[ $(jq 'length' "${dir}/config/databases.json" 2>/dev/null) -gt 0 ]]; then
        echo -e "\n  ${BOLD}Standalone Databases${NC}"
        jq -r 'to_entries[]|"  \(.key) (user: \(.value.user))"' "${dir}/config/databases.json"
    fi

    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  Import all:      ${CYAN}cipi sync import $(basename "$file")${NC}"
    echo -e "  Import specific: ${CYAN}cipi sync import $(basename "$file") app1 app2${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    rm -rf "$tmp"
}

# ── IMPORT ────────────────────────────────────────────────────

_sync_import() {
    local file=""
    local -a selected_apps=()

    parse_args "$@"
    local run_deploy="${ARG_deploy:-false}"
    local skip_confirm="${ARG_yes:-false}"
    local update_mode="${ARG_update:-false}"
    local passphrase="${ARG_passphrase:-}"

    for arg in "$@"; do
        [[ "$arg" == --* ]] && continue
        if [[ -z "$file" && ( "$arg" == *.tar.gz || "$arg" == *.tar.gz.enc ) ]]; then
            file="$arg"
        else
            [[ -n "$arg" ]] && selected_apps+=("$arg")
        fi
    done

    [[ -z "$file" ]] && { error "Usage: cipi sync import <archive.tar.gz[.enc]> [app1 ...] [--update] [--deploy] [--yes] [--passphrase=...|--passphrase-stdin]"; exit 1; }
    [[ ! -f "$file" ]] && { error "File not found: $file"; exit 1; }
    # --passphrase-stdin: one line on standard input. What `cipi sync push`
    # sends over SSH since 5.18.0 — a passphrase given as --passphrase=… is in
    # this server's process list and in the line sudo writes to auth.log.
    if [[ "${ARG_passphrase_stdin:-}" == "true" ]]; then
        IFS= read -r passphrase || true
        [[ -n "$passphrase" ]] || { error "--passphrase-stdin: no passphrase on standard input"; exit 1; }
    fi

    # Extract archive (handle encrypted archives transparently)
    local tmp; tmp=$(mktemp -d)
    if ! tar -tzf "$file" &>/dev/null; then
        if [[ -z "$passphrase" ]]; then
            # Nobody to ask: said, not a prompt that fails as "Stopped unexpectedly".
            [[ -t 0 ]] || { error "The archive is encrypted and there is no terminal to ask for its passphrase: --passphrase=… or --passphrase-stdin"; rm -rf "$tmp"; exit 1; }
            read -rsp "Archive is encrypted. Enter passphrase: " passphrase || true
            echo
        fi
        CIPI_SYNC_PASSPHRASE="$passphrase" openssl enc -d -aes-256-cbc -pbkdf2 -pass env:CIPI_SYNC_PASSPHRASE -in "$file" 2>/dev/null \
            | tar -xzf - -C "$tmp" 2>/dev/null || { error "Decryption failed or invalid archive"; rm -rf "$tmp"; exit 1; }
    else
        tar -xzf "$file" -C "$tmp" 2>/dev/null || { error "Invalid archive"; rm -rf "$tmp"; exit 1; }
    fi

    local base; base=$(ls "$tmp" | head -1)
    local dir="${tmp}/${base}"
    [[ ! -f "${dir}/manifest.json" ]] && { error "Not a Cipi sync archive"; rm -rf "$tmp"; exit 1; }

    # Read manifest
    local src_ver src_host src_ip
    src_ver=$(jq -r '.cipi_version' "${dir}/manifest.json")
    src_host=$(jq -r '.hostname' "${dir}/manifest.json")
    src_ip=$(jq -r '.ip' "${dir}/manifest.json")

    # Determine which apps to import
    local -a apps=()
    if [[ ${#selected_apps[@]} -gt 0 ]]; then
        for a in "${selected_apps[@]}"; do
            jq -e --arg a "$a" '.[$a]' "${dir}/config/apps.json" &>/dev/null || { error "App '$a' not in archive"; rm -rf "$tmp"; exit 1; }
            apps+=("$a")
        done
    else
        mapfile -t apps < <(jq -r 'keys[]' "${dir}/config/apps.json")
    fi

    local mode_label="Import"
    [[ "$update_mode" == "true" ]] && mode_label="Import/Update"

    echo ""
    echo -e "${BOLD}Cipi Sync ${mode_label}${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  Source:  ${CYAN}${src_host} (${src_ip}) — Cipi v${src_ver}${NC}"
    echo -e "  Target:  ${CYAN}$(hostname) — Cipi v${CIPI_VERSION}${NC}"
    echo -e "  Apps:    ${CYAN}${#apps[@]}${NC} (${apps[*]})"
    [[ "$update_mode" == "true" ]] && echo -e "  Mode:    ${CYAN}update existing + import new${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    # Pre-flight checks
    local -a warnings=() blocked=() existing=() new_apps=() domain_conflict_msgs=()
    for app in "${apps[@]}"; do
        local php_ver; php_ver=$(jq -r --arg a "$app" '.[$a].php' "${dir}/config/apps.json")
        if ! php_is_installed "$php_ver" 2>/dev/null; then
            warnings+=("  ${YELLOW}!${NC} '${app}' needs PHP ${php_ver} — not installed (run: cipi php install ${php_ver})")
        fi

        local app_is_existing=false
        if app_exists "$app" 2>/dev/null || id "$app" &>/dev/null 2>&1; then
            app_is_existing=true
        fi

        if [[ "$app_is_existing" == "true" ]]; then
            if [[ "$update_mode" == "true" ]]; then
                existing+=("$app")
            else
                blocked+=("$app")
            fi
        else
            new_apps+=("$app")
        fi

        # Domain conflict check (exclude self when updating)
        local dom aliases_arr exclude_self=""
        [[ "$app_is_existing" == "true" && "$update_mode" == "true" ]] && exclude_self="$app"
        dom=$(jq -r --arg a "$app" '.[$a].domain' "${dir}/config/apps.json")
        mapfile -t aliases_arr < <(jq -r --arg a "$app" '.[$a].aliases // [] | .[]' "${dir}/config/apps.json")
        local -a to_check=("$dom")
        to_check+=("${aliases_arr[@]}")
        for d in "${to_check[@]}"; do
            [[ -z "$d" ]] && continue
            if domain_is_used_by_other_app "$d" "$exclude_self" 2>/dev/null; then
                domain_conflict_msgs+=("  ${RED}✗${NC} '${app}' domain ${CYAN}${d}${NC} already used by app '${DOMAIN_USED_BY_APP}'")
                [[ ! " ${blocked[*]} " =~ " ${app} " ]] && blocked+=("$app")
            fi
            if domain_is_used_by_panel "$d" 2>/dev/null; then
                domain_conflict_msgs+=("  ${RED}✗${NC} '${app}' domain ${CYAN}${d}${NC} is used by ${DOMAIN_USED_BY_PANEL} on this server")
                [[ ! " ${blocked[*]} " =~ " ${app} " ]] && blocked+=("$app")
            fi
            for other in "${apps[@]}"; do
                [[ "$other" == "$app" ]] && continue
                local other_dom other_aliases
                other_dom=$(jq -r --arg a "$other" '.[$a].domain' "${dir}/config/apps.json")
                other_aliases=$(jq -r --arg a "$other" '.[$a].aliases // [] | join(" ")' "${dir}/config/apps.json")
                if [[ "$d" == "$other_dom" ]] || [[ " ${other_aliases} " == *" ${d} "* ]]; then
                    domain_conflict_msgs+=("  ${RED}✗${NC} '${app}' domain ${CYAN}${d}${NC} conflicts with app '${other}' in same import")
                    [[ ! " ${blocked[*]} " =~ " ${app} " ]] && blocked+=("$app")
                fi
            done
        done
    done

    if [[ ${#blocked[@]} -gt 0 ]]; then
        echo ""
        for dc in "${domain_conflict_msgs[@]}"; do echo -e "$dc"; done
        for b in "${blocked[@]}"; do
            if [[ ! " ${domain_conflict_msgs[*]} " =~ "'${b}'" ]]; then
                echo -e "  ${RED}✗${NC} '${b}' already exists on this server"
            fi
        done
        echo ""
        if [[ "$update_mode" != "true" ]]; then
            error "Cannot import: app(s) already exist or domain conflict."
            echo -e "  ${DIM}Use --update to update existing apps, or exclude them:${NC}"
        else
            error "Cannot import: domain conflict(s) detected."
        fi
        echo -e "  ${DIM}cipi sync import ${file} $(printf '%s ' "${apps[@]}" | sed "s/$(printf '%s ' "${blocked[@]}")//g")${NC}"
        rm -rf "$tmp"; exit 1
    fi

    if [[ ${#existing[@]} -gt 0 ]]; then
        echo ""
        for e in "${existing[@]}"; do
            echo -e "  ${YELLOW}↻${NC} '${e}' exists — will be ${BOLD}updated${NC}"
        done
    fi
    if [[ ${#new_apps[@]} -gt 0 ]]; then
        echo ""
        for n in "${new_apps[@]}"; do
            echo -e "  ${GREEN}+${NC} '${n}' — will be ${BOLD}created${NC}"
        done
    fi

    if [[ ${#warnings[@]} -gt 0 ]]; then
        echo ""
        for w in "${warnings[@]}"; do echo -e "$w"; done
    fi

    if [[ "$skip_confirm" != "true" ]]; then
        echo ""
        confirm "${mode_label} ${#apps[@]} app(s)?" || { info "Cancelled"; rm -rf "$tmp"; exit 0; }
    fi

    echo ""
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/db.sh"
    local -a imported=() updated=() failed=()
    _SYNC_MISSING=()
    source "${CIPI_LIB}/app.sh"

    for app in "${apps[@]}"; do
        local ad="${dir}/apps/${app}"
        local php_ver domain branch repository
        php_ver=$(jq -r --arg a "$app" '.[$a].php' "${dir}/config/apps.json")
        domain=$(jq -r --arg a "$app" '.[$a].domain' "${dir}/config/apps.json")
        branch=$(jq -r --arg a "$app" '.[$a].branch // "main"' "${dir}/config/apps.json")
        repository=$(jq -r --arg a "$app" '.[$a].repository' "${dir}/config/apps.json")
        local home="/home/${app}"

        if ! php_is_installed "$php_ver" 2>/dev/null; then
            warn "PHP ${php_ver} not installed — skipping '${app}'"
            failed+=("$app")
            continue
        fi

        # Route: update existing or create new
        if [[ " ${existing[*]} " =~ " ${app} " ]]; then
            _sync_update_app "$app" "$ad" "$dir" "$php_ver" "$domain" "$branch" "$repository" "" "$run_deploy"
            updated+=("$app")
        else
            _sync_create_app "$app" "$ad" "$dir" "$php_ver" "$domain" "$branch" "$repository" "" "$run_deploy"
            imported+=("$app")
        fi
    done

    rm -rf "$tmp"

    # Remove archive after successful import/update (frees disk space)
    if [[ ${#imported[@]} -gt 0 || ${#updated[@]} -gt 0 ]]; then
        rm -f "$file"
    fi

    # Summary
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  ${GREEN}${BOLD}${mode_label^^} COMPLETE${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    [[ ${#imported[@]} -gt 0 ]] && echo -e "  Created: ${CYAN}${#imported[@]}${NC} (${imported[*]})"
    [[ ${#updated[@]} -gt 0 ]] && echo -e "  Updated: ${CYAN}${#updated[@]}${NC} (${updated[*]})"
    [[ ${#failed[@]} -gt 0 ]]  && echo -e "  Failed:  ${RED}${#failed[@]}${NC} (${failed[*]})"
    _sync_missing_print "Keep the old server until they are here."
    echo ""
    if [[ "$run_deploy" != "true" && ${#imported[@]} -gt 0 ]]; then
        echo -e "  ${BOLD}Next steps for new apps:${NC}"
        for a in "${imported[@]}"; do
            echo -e "    ${CYAN}cipi deploy ${a}${NC}"
        done
        echo -e "    ${CYAN}cipi ssl install <app>${NC}  (for each app)"
    fi
    # A certificate of the operator's own does not travel with the app: its
    # files stayed on the source, and the app is not served with one here
    # until it is installed again.
    local a_custom
    for a_custom in ${imported[@]+"${imported[@]}"} ${updated[@]+"${updated[@]}"}; do
        if [[ "$(app_get "$a_custom" ssl_custom 2>/dev/null || true)" == "true" ]] && ! app_custom_cert_active "$a_custom"; then
            echo -e "  ${YELLOW}'${a_custom}' had a certificate of your own on the source:${NC} ${CYAN}cipi ssl custom ${a_custom} --cert=<file> --key=<file>${NC}"
        fi
    done
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    log_action "SYNC IMPORT: created=${#imported[@]} (${imported[*]}) updated=${#updated[@]} (${updated[*]}) from ${src_host} (${src_ip})"
    cipi_notify \
        "Cipi sync import on $(hostname)" \
        "Apps were imported.\n\nServer: $(hostname)\nCreated: ${imported[*]:-none}\nUpdated: ${updated[*]:-none}\nFrom: ${src_host} (${src_ip})\nTime: $(notify_now)" \
        sync_import
}

# The same for `cipi cache <app> app-rules on`.
_sync_cache_app_rules() {   # <app>
    # shellcheck source=/dev/null
    declare -f cache_app_rules_sync >/dev/null 2>&1 || source "${CIPI_LIB}/cache.sh"
    cache_app_rules_sync "$1" || warn "The sudo rule of the cache rules was refused for '$1' — run: cipi cache $1 app-rules on"
}

# apps.json arrives with the source's yml_auto, but /etc/sudoers.d does not
# travel: without its rule a webhook deploy here would skip cipi.yml while
# `cipi deploy` applied it. Bring the rule in line with the imported flag.
_sync_yml_auto_sudoers() {
    local app="$1"
    # shellcheck source=/dev/null
    declare -f yml_auto_sudoers_sync >/dev/null 2>&1 || source "${CIPI_LIB}/yml.sh"
    yml_auto_sudoers_sync "$app" \
        || warn "cipi.yml auto-apply: sudoers rule rejected for '${app}' — run: cipi yml auto ${app} on"
}

# ── CREATE APP (fresh import) ─────────────────────────────────

# ~/logs/<name> → /var/log/cipi-apps/<app>/<name> for every log the app's
# restored supervisor file names.
_sync_supervisor_log_links() {
    local app="$1" n
    local -a names=()
    while IFS= read -r n; do
        [[ -n "$n" ]] && names+=("$n")
    done < <(sed -n "s#^stdout_logfile=/var/log/cipi-apps/${app}/\\([A-Za-z0-9._-]*\\)\$#\\1#p" "/etc/supervisor/conf.d/${app}.conf" 2>/dev/null | sort -u)
    [[ ${#names[@]} -gt 0 ]] && app_log_links "$app" "${names[@]}"
    return 0
}

_sync_create_app() {
    local app="$1" ad="$2" dir="$3" php_ver="$4" domain="$5" branch="$6" repository="$7" dbr="$8" run_deploy="$9"
    local home="/home/${app}"

    # WordPress, Symfony, Laravel Rust and Laravel Go: Cipi's own create, then the archive over it.
    local sync_kind; sync_kind=$(_sync_typed_kind "$(jq -c --arg a "$app" '.[$a]' "${dir}/config/apps.json" 2>/dev/null)")
    if [[ -n "$sync_kind" ]]; then
        _sync_create_typed_app "$app" "$ad" "$dir" "$sync_kind" "$php_ver" "$domain" "$branch" "$repository" "$run_deploy"
        return $?
    fi
    if [[ "$(jq -r --arg a "$app" '.[$a].runtime // empty' "${dir}/config/apps.json" 2>/dev/null)" == "node" ]]; then
        warn "'${app}' is a Node app — sync does not recreate those yet. Here: cipi app create --node=… then cipi deploy ${app}"
        return 0
    fi
    local custom=false; _sync_is_custom "$(jq -c --arg a "$app" '.[$a]' "${dir}/config/apps.json" 2>/dev/null)" && custom=true
    echo -e "\n${BOLD}Creating '${app}'...${NC}"
    echo "────────────────────────────────────────────────"

    # 1. Linux user
    step "User..."
    local user_pass; user_pass=$(generate_password 40)
    # Not in www-data: see `cipi app create` (lib/app.sh).
    useradd -m -s /bin/bash -G cipi-apps "$app"
    app_ssh_apply_default "$app"
    echo "${app}:${user_pass}" | chpasswd
    chmod 750 "$home"
    usermod -aG "$app" www-data
    success "User"

    # 2. Directories
    step "Directories..."
    if [[ "$custom" == true ]]; then
        mkdir -p "${home}"/{shared,logs,.ssh,.deployer}
    else
        mkdir -p "${home}"/{shared/storage/{app/public,framework/{cache/data,sessions,views},logs},logs,.ssh,.deployer}
    fi
    cat > "${home}/.bashrc" <<BASH
export PATH="/usr/local/bin:\$PATH"
alias php='/usr/bin/php${php_ver}'
alias artisan='php ${home}/current/artisan'
alias composer='/usr/bin/php${php_ver} /usr/local/bin/composer'
alias tinker='artisan tinker'
alias deploy='/usr/bin/php${php_ver} /usr/local/bin/dep deploy -f ${home}/.deployer/deploy.php'
PS1='\[\033[0;32m\]\u\[\033[0m\]@\h:\[\033[0;34m\]\w\[\033[0m\]\$ '
BASH
    success "Directories"

    # 3. SSH keys
    step "SSH keys..."
    if [[ -d "${ad}/ssh" ]]; then
        for f in id_ed25519 id_ed25519.pub known_hosts config authorized_keys; do
            [[ -f "${ad}/ssh/${f}" ]] && cp "${ad}/ssh/${f}" "${home}/.ssh/${f}"
        done
        chmod 700 "${home}/.ssh"
        chmod 600 "${home}/.ssh/"* 2>/dev/null || true
        ssh-keyscan -H localhost 127.0.0.1 2>/dev/null >> "${home}/.ssh/known_hosts"
        success "SSH keys (restored from source)"
    else
        sudo -u "$app" ssh-keygen -t ed25519 -C "${app}@cipi" -f "${home}/.ssh/id_ed25519" -N "" -q
        cat "${home}/.ssh/id_ed25519.pub" >> "${home}/.ssh/authorized_keys"
        source "${CIPI_LIB}/git.sh"
        local _sync_repo=""
        _sync_repo=$(jq -r --arg a "$app" '.[$a].repository // empty' "${dir}/config/apps.json" 2>/dev/null || true)
        git_seed_app_known_hosts "${home}/.ssh/known_hosts" "$_sync_repo"
        chmod 600 "${home}/.ssh/authorized_keys" "${home}/.ssh/known_hosts"
        warn "SSH keys (generated new — update deploy key on git provider)"
    fi
    _sync_git_credentials "$app" "$ad"

    # 4. Database
    local eng db_pass db_conn db_port src_db_at
    src_db_at=$(jq -r --arg a "$app" '.[$a].db_at // empty' "${dir}/config/apps.json" 2>/dev/null || true)
    eng=$(jq -r --arg a "$app" '.[$a].engine // "mariadb"' "${dir}/config/apps.json" 2>/dev/null)
    [[ -f "${ad}/db.engine" ]] && eng=$(cat "${ad}/db.engine")
    eng=$(db_normalize_engine "$eng" 2>/dev/null || echo "mariadb")
    if [[ "$custom" == true ]]; then
        : # its own, by name, once its entry is saved (step 10): none when it has none
    elif [[ -n "$src_db_at" ]]; then
        : # SQLite, or a database elsewhere (lib/app-db.sh): none is made here
    elif ! db_engine_is_installed "$eng"; then
        error "App '${app}' requires ${eng} but it is not installed. Run: cipi db install ${eng}"
        return 1
    else
        step "Database ($(db_engine_label "$eng"))..."
        db_pass=$(generate_password 40)
        db_create_database "$eng" "$app" "$app" "$db_pass" || { error "Database create failed"; return 1; }
        success "Database (new credentials, ${eng})"

        # 5. DB dump
        if [[ -f "${ad}/db.sql.gz" ]]; then
            step "Restoring database..."
            if db_restore_database "$eng" "$app" "${ad}/db.sql.gz"; then
                success "Database data restored"
            else
                warn "Database restore had issues"
            fi
        fi
    fi

    # 6. .env
    step ".env..."
    db_conn=$(db_engine_laravel_connection "$eng")
    db_port=$(db_engine_port "$eng")
    if [[ -f "${ad}/env" ]]; then
        cp "${ad}/env" "${home}/shared/.env"
        if [[ -z "$src_db_at" && "$custom" != true ]]; then
            sed -i "s|^DB_CONNECTION=.*|DB_CONNECTION=${db_conn}|" "${home}/shared/.env"
            sed -i "s|^DB_PASSWORD=.*|DB_PASSWORD=${db_pass}|" "${home}/shared/.env"
            sed -i "s|^DB_USERNAME=.*|DB_USERNAME=${app}|" "${home}/shared/.env"
            sed -i "s|^DB_DATABASE=.*|DB_DATABASE=${app}|" "${home}/shared/.env"
            sed -i "s|^DB_HOST=.*|DB_HOST=127.0.0.1|" "${home}/shared/.env"
            if grep -q '^DB_PORT=' "${home}/shared/.env"; then
                sed -i "s|^DB_PORT=.*|DB_PORT=${db_port}|" "${home}/shared/.env"
            else
                sed -i "/^DB_HOST=/a DB_PORT=${db_port}" "${home}/shared/.env"
            fi
        fi
        success ".env (restored$([[ -z "$src_db_at" && "$custom" != true ]] && echo ", DB credentials updated"))"
    elif [[ "$custom" == true ]]; then
        success "None (a custom app)"
    else
        warn "No .env in archive"
    fi

    # 7. auth.json
    [[ -f "${ad}/auth.json" ]] && { cp "${ad}/auth.json" "${home}/shared/auth.json"; success "auth.json"; }

    # 8. Storage
    if [[ -f "${ad}/storage.tar.gz" ]]; then
        step "Storage..."
        tar -xzf "${ad}/storage.tar.gz" -C "${home}/shared/" 2>/dev/null && success "Storage restored" || warn "Storage failed"
    fi
    if [[ -f "${ad}/shared-extra.tar.gz" ]]; then
        step "Shared directories..."
        tar -xzf "${ad}/shared-extra.tar.gz" -C "${home}/shared/" 2>/dev/null && success "Shared directories restored" || warn "Shared directories failed"
    fi

    # 9. Ownership
    chown -R "${app}:${app}" "$home"
    # A source server not yet on 5.5.0 still exports LOG_CHANNEL=daily, and
    # dated Laravel logs that came with the storage go into laravel.log.
    laravel_app_env_single_log "$app" || true
    laravel_logs_unify "$app" >/dev/null || true
    ensure_app_logs_permissions "$app"

    # 10. apps.json
    local app_json
    app_json=$(jq --arg a "$app" --arg e "$eng" --argjson custom "$custom" '.[$a] | if $custom then . else . + {engine: (.engine // $e)} end' "${dir}/config/apps.json")
    app_save "$app" "$app_json"
    if [[ "$custom" == true ]]; then
        _sync_import_custom_databases "$app" "$ad" true
        _sync_import_custom_files "$app" "$ad" true
    fi
    if [[ -n "$src_db_at" ]]; then _sync_import_elsewhere "$app" "$ad"; fi
    # The webhook of cipi/agent reads the deploy branch from .env (5.7.2).
    if [[ "$(app_get "$app" runtime)" != "node" ]]; then
        app_env_set_deploy_branch "$app" "$branch"
    fi
    # The post-deploy runner reads the environment label from .env (5.8.0).
    app_env_set_environment "$app" "$(app_env_label "$app")" || true
    # Its own Valkey on this server (5.9.0): the REDIS_* lines it arrived
    # with name the server it left.
    if [[ -f "${CIPI_LIB}/valkey.sh" && "$(app_get "$app" custom)" != "true" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/valkey.sh"
        valkey_sync_adopt "$app" || true
    fi
    # A WordPress with its object cache on (5.20.0): its wp-config.php names
    # the instance it had on the server it left.
    if [[ -f "${CIPI_LIB}/object-cache.sh" && "$(app_get "$app" custom)" == "true" ]] \
       && [[ "$(vault_read apps.json | jq -r --arg a "$app" '.[$a].object_cache.enabled // false | tostring')" == "true" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/object-cache.sh"
        ocache_sync_adopt "$app" || true
    fi

    # 11. PHP-FPM (skipped for Octane apps)
    local sync_octane sync_octane_port
    sync_octane=$(echo "$app_json" | jq -r '.octane // empty')
    sync_octane_port=$(echo "$app_json" | jq -r '.octane_port // empty')
    if [[ -n "$sync_octane" ]]; then
        step "PHP-FPM..."
        success "Skipped (Octane)"
        _ensure_nginx_octane_map
    else
        step "PHP-FPM..."
        if [[ "$custom" == true && -n "$(app_get "$app" webhook_token)" ]]; then
            _create_fpm_pool "$app" "$php_ver" generic
        else
            _create_fpm_pool "$app" "$php_ver"
        fi
        reload_php_fpm "$php_ver"
        success "PHP-FPM ${php_ver}"
    fi

    # 12. Nginx
    step "Nginx..."
    _create_nginx_vhost "$app" "$domain" "$php_ver"
    ln -sf "/etc/nginx/sites-available/${app}" "/etc/nginx/sites-enabled/${app}"
    reload_nginx
    success "Nginx → ${domain}"

    # 13. Supervisor
    step "Workers..."
    if [[ -f "${ad}/supervisor.conf" ]] && [[ -s "${ad}/supervisor.conf" ]]; then
        # A file exported before 5.9.0 logs to ~/logs: root's directory instead
        # (app_log_dir in common.sh), with the symlinks in ~/logs.
        app_log_dir_ensure "$app" || true
        sed -e "s|/usr/bin/php[0-9]\.[0-9]|/usr/bin/php${php_ver}|g" \
            -e "s|^stdout_logfile=/home/${app}/logs/|stdout_logfile=/var/log/cipi-apps/${app}/|" "${ad}/supervisor.conf" \
            > "/etc/supervisor/conf.d/${app}.conf"
        _sync_supervisor_log_links "$app"
        success "Workers (restored)"
    elif [[ "$custom" == true ]]; then
        echo "" > "/etc/supervisor/conf.d/${app}.conf"
        success "None"
    else
        echo "" > "/etc/supervisor/conf.d/${app}.conf"
        _create_supervisor_worker "$app" "$php_ver" "default"
        if [[ -n "$sync_octane" && -n "$sync_octane_port" ]]; then
            _create_supervisor_octane "$app" "$php_ver" "$sync_octane_port"
            success "Worker + Octane (:${sync_octane_port})"
        else
            success "Worker (default)"
        fi
    fi
    reload_supervisor

    # 14. Crontab (respect schedule=off)
    step "Crontab..."
    local sync_schedule
    sync_schedule=$(echo "$app_json" | jq -r '.schedule // "on"')
    local schedule_block="# Laravel Scheduler (disabled by cipi schedule off)
"
    if [[ "$sync_schedule" != "off" ]]; then
        schedule_block="# Laravel Scheduler
* * * * * /usr/bin/php${php_ver} ${home}/current/artisan schedule:run >> /dev/null 2>&1$(schedule_heartbeat "$home")
"
    fi
    if [[ "$custom" == true ]]; then
        # Its own, as it was: Laravel's scheduler ran every minute here, on an
        # artisan that does not exist, and the lines the app had were lost.
        if [[ -s "${ad}/crontab" ]]; then crontab -u "$app" - < "${ad}/crontab" || warn "The crontab of '${app}' could not be restored"; fi
        [[ -z "$(app_get "$app" webhook_token)" ]] || app_deploy_trigger_cron_ensure "$app" || true
    else
        cat <<CRON | crontab -u "$app" -
${schedule_block}# Cipi deploy trigger
* * * * * test -f ${home}/.deploy-trigger && mv -f ${home}/.deploy-trigger ${home}/.deploy-trigger.run && /usr/local/bin/cipi-app-deploy ${app} ${php_ver} webhook >/dev/null 2>&1
CRON
    fi
    # Restore reverb/horizon/octane supervisor extras when conf was empty
    if [[ ! -f "${ad}/supervisor.conf" ]] || [[ ! -s "${ad}/supervisor.conf" ]]; then
        local sync_reverb sync_reverb_port sync_horizon
        sync_reverb=$(echo "$app_json" | jq -r '.reverb // empty')
        sync_reverb_port=$(echo "$app_json" | jq -r '.reverb_port // empty')
        sync_horizon=$(echo "$app_json" | jq -r '.horizon // empty')
        if [[ "$sync_horizon" == "true" ]]; then
            _supervisor_remove_program "$app" "${app}-worker-default" 2>/dev/null || true
            _create_supervisor_horizon "$app" "$php_ver"
        fi
        if [[ -n "$sync_reverb" && -n "$sync_reverb_port" ]]; then
            _create_supervisor_reverb "$app" "$php_ver" "$sync_reverb_port"
        fi
        reload_supervisor
    fi
    success "Crontab"

    # 15. Deployer
    step "Deployer..."
    if [[ -f "${ad}/deploy.php" ]]; then
        mkdir -p "${home}/.deployer"
        cp "${ad}/deploy.php" "${home}/.deployer/deploy.php"
        sed -i "s|set('bin/php', '/usr/bin/php[0-9]\.[0-9]')|set('bin/php', '/usr/bin/php${php_ver}')|" \
            "${home}/.deployer/deploy.php"
        sed -i "s|set('bin/composer', '/usr/bin/php[0-9]\.[0-9] /usr/local/bin/composer')|set('bin/composer', '/usr/bin/php${php_ver} /usr/local/bin/composer')|" \
            "${home}/.deployer/deploy.php"
        if ! grep -q "bin/composer" "${home}/.deployer/deploy.php" 2>/dev/null; then
            sed -i "/set('bin\/php'/a set('bin/composer', '/usr/bin/php${php_ver} /usr/local/bin/composer');" "${home}/.deployer/deploy.php"
        fi
        deployer_audit_ensure_hook "$app" || true
        deployer_unlock_ensure_hook "$app" || true
        deployer_release_name_ensure_hook "$app" || true
        deployer_flow_ensure_hook "$app" || true
        deployer_build_timeout_ensure_hook "$app" || true
        chown -R "${app}:${app}" "${home}/.deployer"
        deployer_shared_ensure_hook "$app" || true
        shared_dirs_recipe_write "$app" || true
        success "Deployer (restored)"
    else
        _create_deployer_config_for_app "$app"
        success "Deployer (recreated)"
    fi

    # 16. Sudoers: the rules `cipi app create` writes (lib/app.sh), all of them.
    # Three were not here: an imported app could not purge a page of its cache
    # nor read how it is set up (#679), and its webhook deploys ended with no
    # notification and no health check.
    cat > "/etc/sudoers.d/cipi-${app}" <<SUDO
${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi-worker restart ${app}
${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi-worker stop ${app}
${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi-worker status ${app}
${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi-app-notify ${app} *
${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi health postdeploy ${app} --auto
${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi-scan-manifest ${app}
${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi-deploy-audit ${app} *
${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi-cache-clear ${app}
${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi-cache-clear ${app} *
SUDO
    chmod 440 "/etc/sudoers.d/cipi-${app}"
    _sync_yml_auto_sudoers "$app"
    _sync_cache_app_rules "$app"

    # 17. Deploy
    if [[ "$run_deploy" == "true" ]]; then
        step "Deploying..."
        if CIPI_DEPLOY_TRIGGER=sync sudo -u "$app" bash -c "cd ${home} && /usr/bin/php${php_ver} /usr/local/bin/dep deploy -f ${home}/.deployer/deploy.php" 2>&1; then
            success "Deploy completed"
        else
            warn "Deploy failed — run manually: cipi deploy ${app}"
        fi
    fi

    echo ""
    echo -e "  ${GREEN}${BOLD}✓ '${app}' created${NC}"
    echo -e "  SSH password: ${CYAN}${user_pass}${NC}"
    if [[ "$custom" == true ]]; then
        if (( ${#SYNC_CUSTOM_DB_NOTES[@]} )); then printf '  Database:     %s\n' "${SYNC_CUSTOM_DB_NOTES[@]}"; fi
    else
        echo -e "  DB password:  ${CYAN}${db_pass}${NC}"
    fi
    echo -e "  ${YELLOW}⚠ Save these credentials!${NC}"
}

# ── UPDATE APP (incremental sync) ────────────────────────────

_sync_update_app() {
    local app="$1" ad="$2" dir="$3" php_ver="$4" domain="$5" branch="$6" repository="$7" dbr="$8" run_deploy="$9"
    local home="/home/${app}"

    local sync_kind; sync_kind=$(_sync_typed_kind "$(vault_read apps.json | jq -c --arg a "$app" '.[$a]')")
    if [[ -n "$sync_kind" ]]; then
        _sync_update_typed_app "$app" "$ad" "$dir" "$sync_kind" "$run_deploy"
        return $?
    fi
    if [[ "$(app_get "$app" runtime)" == "node" ]]; then
        warn "'${app}' is a Node app — skipped (sync does not handle Node apps yet)"
        return 0
    fi
    echo -e "\n${BOLD}Updating '${app}'...${NC}"
    echo "────────────────────────────────────────────────"

    local cur_php; cur_php=$(app_get "$app" php)

    # 1. .env — sync from source but preserve local DB credentials
    if [[ -f "${ad}/env" ]]; then
        step ".env..."
        # This app exists: its .env is read and written as its own user
        # (app_as in common.sh). And the values kept from it are data, never
        # part of a sed script: root pasted them into one, where a "|e" in a
        # DB_PASSWORD line of the app's .env ran a command as root.
        local local_db_pass local_db_user local_db_name local_db_host local_db_port local_db_conn local_db_ca env_cur=""
        local local_redis_host local_redis_port local_redis_pass
        env_cur=$(app_read "$app" "${home}/shared/.env") || env_cur=""
        # Valkey is this server's too (5.9.0): the app's own instance, or
        # the shared one with this server's password — never the source's.
        local_redis_host=$(grep -m1 '^REDIS_HOST=' <<< "$env_cur" | cut -d= -f2- || true)
        local_redis_port=$(grep -m1 '^REDIS_PORT=' <<< "$env_cur" | cut -d= -f2- || true)
        local_redis_pass=$(grep -m1 '^REDIS_PASSWORD=' <<< "$env_cur" | cut -d= -f2- || true)
        # `|| true`: a key this .env does not have (an SQLite app has no
        # DB_HOST) is an empty value here, not the end of the command — under
        # pipefail the failed grep stopped `cipi sync` right here, in silence.
        local_db_pass=$(grep -m1 '^DB_PASSWORD=' <<< "$env_cur" | cut -d= -f2- || true)
        local_db_user=$(grep -m1 '^DB_USERNAME=' <<< "$env_cur" | cut -d= -f2- || true)
        local_db_name=$(grep -m1 '^DB_DATABASE=' <<< "$env_cur" | cut -d= -f2- || true)
        local_db_host=$(grep -m1 '^DB_HOST=' <<< "$env_cur" | cut -d= -f2- || true)
        local_db_port=$(grep -m1 '^DB_PORT=' <<< "$env_cur" | cut -d= -f2- || true)
        local_db_conn=$(grep -m1 '^DB_CONNECTION=' <<< "$env_cur" | cut -d= -f2- || true)
        local_db_ca=$(grep -m1 '^MYSQL_ATTR_SSL_CA=' <<< "$env_cur" | cut -d= -f2- || true)
        # The source's .env with the local DB credentials put back, in one write.
        # A DB_* line the source has not (its app is on SQLite) is added.
        CIPI_KEEP_DB_PASSWORD="$local_db_pass" CIPI_KEEP_DB_USERNAME="$local_db_user" \
        CIPI_KEEP_DB_DATABASE="$local_db_name" CIPI_KEEP_DB_HOST="$local_db_host" \
        CIPI_KEEP_DB_PORT="$local_db_port" CIPI_KEEP_DB_CONNECTION="$local_db_conn" \
        CIPI_KEEP_MYSQL_ATTR_SSL_CA="$local_db_ca" \
        CIPI_KEEP_REDIS_HOST="$local_redis_host" CIPI_KEEP_REDIS_PORT="$local_redis_port" \
        CIPI_KEEP_REDIS_PASSWORD="$local_redis_pass" \
        awk 'BEGIN {
                 n = split("DB_CONNECTION DB_HOST DB_PORT DB_DATABASE DB_USERNAME DB_PASSWORD MYSQL_ATTR_SSL_CA REDIS_HOST REDIS_PORT REDIS_PASSWORD", k, " ")
                 for (i = 1; i <= n; i++) if (ENVIRON["CIPI_KEEP_" k[i]] != "") keep[k[i]] = ENVIRON["CIPI_KEEP_" k[i]]
             }
             { i = index($0, "="); key = (i > 1 ? substr($0, 1, i - 1) : "")
               if (key in keep) { print key "=" keep[key]; seen[key] = 1 } else print }
             END { for (i = 1; i <= 7; i++) if (k[i] in keep && !(k[i] in seen)) print k[i] "=" keep[k[i]] }' "${ad}/env" \
            | app_write "$app" "${home}/shared/.env" 640
        laravel_app_env_single_log "$app" || true
        success ".env (synced, local DB and Valkey credentials preserved)"
    fi

    # 2. auth.json
    if [[ -f "${ad}/auth.json" ]]; then
        app_write "$app" "${home}/shared/auth.json" 640 < "${ad}/auth.json"
        success "auth.json synced"
    fi

    # 3. DB dump — drop and reimport (same engine as local app)
    if [[ -n "$(app_get "$app" db_at)" ]]; then
        _sync_import_elsewhere "$app" "$ad"
        [[ ! -f "${ad}/db.sql.gz" ]] || warn "The archive has a dump of a database server's, and '${app}' has none here — not restored"
    elif [[ -f "${ad}/db.sql.gz" ]]; then
        step "Database sync..."
        local eng; eng=$(app_get "$app" engine); [[ -z "$eng" ]] && eng="mariadb"
        [[ -f "${ad}/db.engine" ]] && eng=$(cat "${ad}/db.engine")
        eng=$(db_normalize_engine "$eng" 2>/dev/null || echo "mariadb")
        if db_engine_is_installed "$eng" && db_restore_database "$eng" "$app" "${ad}/db.sql.gz"; then
            success "Database data synced (${eng})"
        else
            warn "Database sync had issues"
        fi
    fi

    # 4. Storage
    if [[ -f "${ad}/storage.tar.gz" ]]; then
        step "Storage sync..."
        # Unpacked by the app's user: root unpacked it into shared/ and then
        # ran chown -R on shared/storage — both through whatever `shared` was.
        _sync_import_storage "$app" "${ad}/storage.tar.gz" && \
            success "Storage synced" || warn "Storage sync failed"
        laravel_logs_unify "$app" >/dev/null || true
        ensure_app_logs_permissions "$app"
    fi
    _sync_import_extra_shared "$app" "$ad"
    local custom=false here_dbs=null
    if _sync_is_custom "$(vault_read apps.json | jq -c --arg a "$app" '.[$a]')"; then
        custom=true
        _sync_import_custom_files "$app" "$ad" false
        here_dbs=$(vault_read apps.json | jq -c --arg a "$app" '.[$a].databases // null')
    fi

    # 5. PHP version change
    if [[ "$php_ver" != "$cur_php" ]]; then
        step "PHP ${cur_php} → ${php_ver}..."
        if [[ -n "$(app_get "$app" octane)" ]]; then
            rm -f "/etc/php/${cur_php}/fpm/pool.d/${app}.conf" 2>/dev/null || true
        else
            rm -f "/etc/php/${cur_php}/fpm/pool.d/${app}.conf"
            _create_fpm_pool "$app" "$php_ver"
            reload_php_fpm "$cur_php" 2>/dev/null || true
            reload_php_fpm "$php_ver"
        fi
        sed -i "s|/usr/bin/php[0-9]\.[0-9]|/usr/bin/php${php_ver}|g" "/etc/supervisor/conf.d/${app}.conf" 2>/dev/null
        reload_supervisor
        # An app with no crontab (a custom app): crontab -l fails, and under
        # pipefail the whole pipeline did too — the import stopped there, with
        # the apps after this one not imported (as cipi app edit --php did).
        local cron_now=""
        if cron_now=$(crontab -u "$app" -l 2>/dev/null); then
            sed "s|php${cur_php}|php${php_ver}|g" <<< "$cron_now" | crontab -u "$app" -
        fi
        # The app's own files, edited as the app's user.
        app_sed "$app" "${home}/.bashrc" "s|php${cur_php}|php${php_ver}|g" 2>/dev/null
        app_sed "$app" "${home}/.deployer/deploy.php" \
            -e "s|set('bin/php', '/usr/bin/php[0-9]\.[0-9]')|set('bin/php', '/usr/bin/php${php_ver}')|" \
            -e "s|set('bin/composer', '/usr/bin/php[0-9]\.[0-9] /usr/local/bin/composer')|set('bin/composer', '/usr/bin/php${php_ver} /usr/local/bin/composer')|" 2>/dev/null
        local dp_now=""
        dp_now=$(app_read "$app" "${home}/.deployer/deploy.php") || dp_now=""
        if ! grep -q "bin/composer" <<< "$dp_now"; then
            app_sed "$app" "${home}/.deployer/deploy.php" "/set('bin\/php'/a set('bin/composer', '/usr/bin/php${php_ver} /usr/local/bin/composer');" 2>/dev/null
        fi
        # A custom app has no shared/.env.
        if [[ -f "${home}/shared/.env" ]]; then
            app_sed "$app" "${home}/shared/.env" "s|^CIPI_PHP_VERSION=.*|CIPI_PHP_VERSION=${php_ver}|" 2>/dev/null
        fi
        success "PHP → ${php_ver}"
    fi

    # 6. Update apps.json (aliases, branch, repository, etc.)
    # Where the database is, is this server's to say (lib/app-db.sh).
    local app_json; app_json=$(jq --arg a "$app" --arg at "$(app_get "$app" db_at)" \
        '.[$a] | if $at == "" then del(.db_at) else .db_at = $at end' "${dir}/config/apps.json")
    # The links of a custom app are to databases of this server.
    [[ "$custom" != true ]] || app_json=$(jq -c --argjson d "$here_dbs" 'if $d == null then del(.databases) else .databases = $d end' <<< "$app_json")
    app_save "$app" "$app_json"
    if [[ "$custom" == true ]]; then
        _sync_import_custom_databases "$app" "$ad" false
        if (( ${#SYNC_CUSTOM_DB_NOTES[@]} )); then printf '  Database:     %s\n' "${SYNC_CUSTOM_DB_NOTES[@]}"; fi
    fi
    # valkey_port came with the entry: what counts is the instance here.
    if [[ -f "${CIPI_LIB}/valkey.sh" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/valkey.sh"
        valkey_sync_keep "$app" || true
    fi
    _sync_yml_auto_sudoers "$app"
    _sync_cache_app_rules "$app"
    # The webhook of cipi/agent reads the deploy branch from .env (5.7.2).
    if [[ "$(app_get "$app" runtime)" != "node" ]]; then
        app_env_set_deploy_branch "$app" "$branch"
    fi
    # The post-deploy runner reads the environment label from .env (5.8.0).
    app_env_set_environment "$app" "$(app_env_label "$app")" || true

    # 7. Regenerate nginx vhost (picks up alias changes / Octane proxy)
    step "Nginx..."
    [[ -n "$(app_get "$app" octane)" ]] && _ensure_nginx_octane_map
    _create_nginx_vhost "$app" "$domain" "$php_ver"
    ln -sf "/etc/nginx/sites-available/${app}" "/etc/nginx/sites-enabled/${app}"
    reload_nginx
    success "Nginx → ${domain}"

    # 8. Supervisor (restore if changed)
    if [[ -f "${ad}/supervisor.conf" ]] && [[ -s "${ad}/supervisor.conf" ]]; then
        step "Workers..."
        app_log_dir_ensure "$app" || true
        sed -e "s|/usr/bin/php[0-9]\.[0-9]|/usr/bin/php${php_ver}|g" \
            -e "s|^stdout_logfile=/home/${app}/logs/|stdout_logfile=/var/log/cipi-apps/${app}/|" "${ad}/supervisor.conf" \
            > "/etc/supervisor/conf.d/${app}.conf"
        _sync_supervisor_log_links "$app"
        reload_supervisor
        success "Workers synced"
    fi

    # 9. Deployer config
    if [[ -f "${ad}/deploy.php" ]]; then
        step "Deployer..."
        # Prepared in a file of root's, then written by the app's user.
        local dp_tmp; dp_tmp=$(mktemp)
        sed -e "s|set('bin/php', '/usr/bin/php[0-9]\.[0-9]')|set('bin/php', '/usr/bin/php${php_ver}')|" \
            -e "s|set('bin/composer', '/usr/bin/php[0-9]\.[0-9] /usr/local/bin/composer')|set('bin/composer', '/usr/bin/php${php_ver} /usr/local/bin/composer')|" \
            "${ad}/deploy.php" > "$dp_tmp"
        if ! grep -q "bin/composer" "$dp_tmp" 2>/dev/null; then
            sed -i "/set('bin\/php'/a set('bin/composer', '/usr/bin/php${php_ver} /usr/local/bin/composer');" "$dp_tmp"
        fi
        local dp_rc=0
        app_write "$app" "${home}/.deployer/deploy.php" < "$dp_tmp" || dp_rc=$?
        rm -f "$dp_tmp"
        [[ $dp_rc -eq 0 ]] || { error "Cannot write ${home}/.deployer/deploy.php"; exit 1; }
        success "Deployer synced"
    fi

    # 10. Fix ownership
    chown -h -R "${app}:${app}" "${home}/shared" "${home}/.deployer" "${home}/.ssh" "${home}/.bashrc" 2>/dev/null

    # 11. Deploy
    if [[ "$run_deploy" == "true" ]]; then
        step "Deploying..."
        if CIPI_DEPLOY_TRIGGER=sync sudo -u "$app" bash -c "cd ${home} && /usr/bin/php${php_ver} /usr/local/bin/dep deploy -f ${home}/.deployer/deploy.php" 2>&1; then
            success "Deploy completed"
        else
            warn "Deploy failed — run manually: cipi deploy ${app}"
        fi
    fi

    echo ""
    echo -e "  ${GREEN}${BOLD}↻ '${app}' updated${NC}"
}

# ── PUSH (export + transfer + optional remote import) ─────────

_sync_push() {
    panel_access_guard "sync push <app> --host=<target> --import"
    parse_args "$@"

    local remote_host="${ARG_host:-}" remote_port="${ARG_port:-}" remote_user="${ARG_user:-cipi}"
    local remote_import="${ARG_import:-false}"
    local with_db="${ARG_with_db:-false}"
    local with_storage="${ARG_with_storage:-false}"
    local passphrase="${ARG_passphrase:-}"
    # Nobody to ask: the panel (sudo by www-data), a cron, a pipe. Nothing is
    # prompted for then — what is missing is said, and the command ends.
    local unattended=false
    [[ -t 0 ]] || unattended=true
    [[ "${SUDO_USER:-}" == "www-data" ]] && unattended=true

    # Collect app names (positional args, excluding --flags)
    local -a app_args=()
    for arg in "$@"; do
        [[ "$arg" == --* ]] && continue
        app_args+=("$arg")
    done
    local a
    for a in "${app_args[@]}"; do
        app_exists "$a" || { error "App '${a}' not found"; exit 1; }
    done

    # Interactive prompts for connection details
    if [[ -z "$remote_host" && "$unattended" == true ]]; then
        error "Target server required: --host=<IP or hostname>"; exit 1
    fi
    [[ -z "$remote_host" ]] && read_input "Target server (IP or hostname)" "" remote_host
    [[ -z "$remote_host" ]] && { error "Target server required"; exit 1; }
    if [[ -z "$remote_port" ]]; then
        if [[ "$unattended" == true ]]; then remote_port=22; else read_input "SSH port" "22" remote_port; fi
    fi
    _sync_valid_target "$remote_host" "$remote_port" "$remote_user" || exit 1

    # --auto-passphrase: a passphrase made here for this one transfer — never
    # shown, never stored, handed to the target's import over SSH on standard
    # input. Only with --import: an archive left on the target for later needs
    # a passphrase somebody knows.
    if [[ "${ARG_auto_passphrase:-}" == "true" ]]; then
        [[ "$remote_import" == "true" ]] || { error "--auto-passphrase goes with --import: nobody would know the passphrase of an archive left for later"; exit 1; }
        [[ -z "$passphrase" ]] || { error "--auto-passphrase and --passphrase= are one or the other"; exit 1; }
        passphrase=$(generate_password 48)
    elif [[ -z "$passphrase" && "$unattended" == true ]]; then
        error "A passphrase is needed to encrypt the archive: --auto-passphrase (with --import), or --passphrase=…"; exit 1
    fi

    echo ""
    info "Target: ${remote_user}@${remote_host}:${remote_port}"

    # Use cipi's sync key (works when cipi is run as root)
    local ssh_identity="/home/cipi/.ssh/id_ed25519"
    local ssh_opts="-o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -p ${remote_port}"
    [[ -f "$ssh_identity" ]] && ssh_opts="-i ${ssh_identity} ${ssh_opts}"

    # Test SSH connectivity
    step "Testing SSH connection..."
    if ! ssh ${ssh_opts} -o BatchMode=yes "${remote_user}@${remote_host}" "echo ok" </dev/null &>/dev/null; then
        if [[ "$unattended" == true ]]; then
            error "Cannot connect to ${remote_user}@${remote_host}:${remote_port} with this server's sync key"
            echo "  The target has to trust it: on the target, cipi sync trust — with the key of: cipi sync pubkey"
            exit 1
        fi
        echo ""
        warn "SSH key-based auth failed. Trying with password..."
        echo -e "${DIM}  You may be prompted for the password of ${remote_user}@${remote_host}${NC}"
        echo ""
        if ! ssh ${ssh_opts} "${remote_user}@${remote_host}" "echo ok" </dev/tty; then
            error "Cannot connect to ${remote_user}@${remote_host}:${remote_port}"
            echo ""
            echo -e "  ${BOLD}Troubleshooting:${NC}"
            echo -e "  ${DIM}1. Check the IP/hostname is correct${NC}"
            echo -e "  ${DIM}2. Ensure SSH is running on port ${remote_port}${NC}"
            echo -e "  ${DIM}3. Trust this server's key on remote: cipi sync trust${NC}"
            echo -e "  ${DIM}4. Show this server's public key: cipi sync pubkey${NC}"
            exit 1
        fi
    fi
    success "SSH connection OK"

    # Verify Cipi is installed on remote (use 'cipi version' — cipi can only sudo cipi *)
    step "Checking Cipi on remote..."
    local remote_ver
    remote_ver=$(ssh ${ssh_opts} "${remote_user}@${remote_host}" \
        "sudo cipi version 2>/dev/null" </dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1)
    if [[ -z "$remote_ver" ]]; then
        error "Cipi is not installed on ${remote_host}"
        echo -e "  ${DIM}Install it first: curl -sSL https://cipi.sh/setup.sh | sudo bash${NC}"
        exit 1
    fi
    success "Remote Cipi v${remote_ver}"
    # The passphrase reaches an import of 5.18.0 on standard input; an older
    # one only takes it as a flag, which its sudo writes to auth.log. A
    # passphrase somebody chose still goes that way there, as it always did;
    # the one made here does not.
    local remote_stdin=false
    [[ "$(printf '%s\n' "5.18.0" "$remote_ver" | sort -V | head -n 1)" == "5.18.0" ]] && remote_stdin=true
    if [[ "${ARG_auto_passphrase:-}" == "true" && "$remote_stdin" != true ]]; then
        error "--auto-passphrase needs Cipi 5.18.0+ on the target (it has v${remote_ver}): there, cipi self-update"
        exit 1
    fi

    # Build export flags (--internal-push suppresses manual transfer instructions)
    local -a export_flags=("--internal-push")
    [[ "$with_db" == "true" ]] && export_flags+=("--with-db")
    [[ "$with_storage" == "true" ]] && export_flags+=("--with-storage")
    [[ -n "$passphrase" ]] && export_flags+=("--passphrase=${passphrase}")

    # Run local export
    echo ""
    info "Phase 1: Export"
    echo "────────────────────────────────────────────────"
    _sync_export "${app_args[@]}" "${export_flags[@]}" 2>&1

    # The archive this export wrote, and no other. There was a fallback, the
    # newest /tmp/cipi-sync-*.tar.gz(.enc): a file any local user can put in
    # /tmp, which would have been sent to the target and imported there as root.
    local archive="${_SYNC_LAST_ARCHIVE:-}"
    _SYNC_LAST_ARCHIVE=""
    [[ -n "$archive" && -f "$archive" && ! -L "$archive" ]] || { error "Export archive not found"; exit 1; }

    local archive_name; archive_name=$(basename "$archive")
    local archive_sz; archive_sz=$(du -h "$archive" | cut -f1)

    # Transfer via rsync (falls back to scp) — run as cipi user so ~/.ssh/id_ed25519 is used
    echo ""
    info "Phase 2: Transfer (${archive_sz})"
    echo "────────────────────────────────────────────────"
    step "Sending ${archive_name} → ${remote_host}:/tmp/"

    local rsync_ssh="ssh -p ${remote_port} -o StrictHostKeyChecking=accept-new"
    local scp_opts="-P ${remote_port} -o StrictHostKeyChecking=accept-new"

    local transferred=false
    if command -v rsync &>/dev/null; then
        if sudo -u cipi rsync -az --progress -e "$rsync_ssh" \
                "$archive" "${remote_user}@${remote_host}:/tmp/${archive_name}"; then
            success "Transfer complete (rsync)"
            transferred=true
        else
            warn "rsync failed, trying scp..."
        fi
    fi
    if [[ "$transferred" != "true" ]]; then
        if sudo -u cipi scp ${scp_opts} "$archive" "${remote_user}@${remote_host}:/tmp/${archive_name}"; then
            success "Transfer complete (scp)"
            transferred=true
        fi
    fi
    if [[ "$transferred" != "true" ]]; then
        error "Transfer failed (tried rsync and scp)"
        echo -e "  ${DIM}Ensure cipi sync trust was run on ${remote_host}${NC}"
        echo -e "  ${DIM}Test manually: sudo -u cipi scp -P ${remote_port} ${archive} ${remote_user}@${remote_host}:/tmp/${NC}"
        exit 1
    fi

    # Clean up local archive
    rm -f "$archive"

    # Remote import (optional)
    if [[ "$remote_import" == "true" ]]; then
        echo ""
        info "Phase 3: Remote Import"
        echo "────────────────────────────────────────────────"
        local -a remote_cmd=("sudo" "cipi" "sync" "import" "/tmp/${archive_name}" "--yes" "--update")
        [[ ${#app_args[@]} -gt 0 ]] && remote_cmd+=("${app_args[@]}")
        local rc=0
        if [[ -n "$passphrase" && "$remote_stdin" == true ]]; then
            # On the import's standard input: not in the target's process list, nor in its auth.log.
            remote_cmd+=("--passphrase-stdin")
            step "Running: ${remote_cmd[*]}"
            echo ""
            printf '%s\n' "$passphrase" | ssh ${ssh_opts} "${remote_user}@${remote_host}" "${remote_cmd[*]}" || rc=$?
        else
            step "Running: ${remote_cmd[*]}${passphrase:+ --passphrase=…}"
            [[ -n "$passphrase" ]] && remote_cmd+=("--passphrase=${passphrase}")
            echo ""
            if [[ "$unattended" == true ]]; then
                ssh ${ssh_opts} "${remote_user}@${remote_host}" "${remote_cmd[*]}" </dev/null || rc=$?
            else
                ssh -t ${ssh_opts} "${remote_user}@${remote_host}" "${remote_cmd[*]}" || rc=$?
            fi
        fi
        echo ""
        if [[ $rc -eq 0 ]]; then
            success "Remote import completed"
        elif [[ "${ARG_auto_passphrase:-}" == "true" ]]; then
            # Nobody knows the passphrase of this archive: it is of no use on the target.
            ssh ${ssh_opts} "${remote_user}@${remote_host}" "rm -f '/tmp/${archive_name}'" </dev/null &>/dev/null || true
            error "Remote import failed (exit ${rc}) — nothing more was changed on ${remote_host}; the archive was removed from it"
            log_action "SYNC PUSH FAILED: → ${remote_user}@${remote_host}:${remote_port} import exit=${rc}"
            exit 1
        else
            warn "Remote import exited with code ${rc}"
            echo -e "  ${DIM}You can retry manually on the remote:${NC}"
            echo -e "  ${CYAN}ssh -p ${remote_port} ${remote_user}@${remote_host}${NC}"
            echo -e "  ${CYAN}cipi sync import /tmp/${archive_name}${NC}"
            [[ "$unattended" == true ]] && { log_action "SYNC PUSH FAILED: → ${remote_user}@${remote_host}:${remote_port} import exit=${rc}"; exit 1; }
        fi
    else
        echo ""
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo -e "  ${GREEN}${BOLD}PUSH COMPLETE${NC}"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo -e "  Archive:  ${CYAN}/tmp/${archive_name}${NC} on ${CYAN}${remote_host}${NC}"
        echo ""
        echo -e "  ${BOLD}Next: SSH into the target and import${NC}"
        echo -e "  ${CYAN}ssh -p ${remote_port} ${remote_user}@${remote_host}${NC}"
        echo -e "  ${CYAN}cipi sync list /tmp/${archive_name}${NC}"
        echo -e "  ${CYAN}cipi sync import /tmp/${archive_name}${NC}"
        echo ""
        echo -e "  ${DIM}Or re-run with --import to auto-import:${NC}"
        echo -e "  ${CYAN}cipi sync push ${app_args[*]} --host=${remote_host} --port=${remote_port} --import${NC}"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    fi

    log_action "SYNC PUSH: → ${remote_user}@${remote_host}:${remote_port} import=${remote_import}"
    cipi_notify \
        "Cipi sync push on $(hostname)" \
        "Apps were pushed to a remote server.\n\nServer: $(hostname)\nRemote: ${remote_user}@${remote_host}:${remote_port}\nImport on remote: ${remote_import}\nTime: $(notify_now)" \
        sync_push
}

# ── PUBKEY (show this server's sync public key) ──────────────

# A target of `cipi sync push`: what may follow user@ and -p on an ssh command
# line. Checked before anything is run — the panel sends these.
_sync_valid_target() {   # <host> <port> <user>
    [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9.:-]{0,252}[A-Za-z0-9])?$ ]] || { error "Invalid target '${1}': an IP address or a hostname"; return 1; }
    [[ "$2" =~ ^[0-9]{1,5}$ ]] && (( 10#$2 >= 1 && 10#$2 <= 65535 )) || { error "Invalid SSH port '${2}'"; return 1; }
    [[ "$3" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || { error "Invalid SSH user '${3}'"; return 1; }
}

# cipi sync check --host=H [--port=22] [--user=cipi] [--json]
# Can this server push to that one? Its sync key is accepted there, and Cipi
# answers. Nothing is sent and nothing changes on either side — except the
# target's host key, kept in known_hosts the first time, as push does.
_sync_check() {
    parse_args "$@"
    local host="${ARG_host:-}" port="${ARG_port:-22}" user="${ARG_user:-cipi}" want_json="${ARG_json:-false}"
    local ok=false reason="" ver="" stdin_ok=false
    [[ -n "$host" && "$host" != "true" ]] || { error "Usage: cipi sync check --host=<IP or hostname> [--port=22] [--user=cipi] [--json]"; exit 1; }
    _sync_valid_target "$host" "$port" "$user" || exit 1
    local ident="/home/cipi/.ssh/id_ed25519"
    local ssh_opts="-o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o BatchMode=yes -p ${port}"
    [[ -f "$ident" ]] && ssh_opts="-i ${ident} ${ssh_opts}"
    local err
    if [[ ! -f "$ident" ]]; then
        reason="no-key"
    elif ! err=$(ssh ${ssh_opts} "${user}@${host}" "echo ok" </dev/null 2>&1 >/dev/null); then
        case "$err" in
            *"Permission denied"*)                                   reason="not-trusted" ;;
            *"REMOTE HOST IDENTIFICATION HAS CHANGED"*|*"Host key verification failed"*) reason="host-key-changed" ;;
            *)                                                       reason="unreachable" ;;
        esac
    else
        ver=$(ssh ${ssh_opts} "${user}@${host}" "sudo cipi version 2>/dev/null" </dev/null 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1 || true)
        if [[ -z "$ver" ]]; then
            reason="no-cipi"
        else
            ok=true
            [[ "$(printf '%s\n' "5.18.0" "$ver" | sort -V | head -n 1)" == "5.18.0" ]] && stdin_ok=true
        fi
    fi
    local say=""
    case "$reason" in
        no-key)           say="This server has no sync key (/home/cipi/.ssh/id_ed25519)" ;;
        not-trusted)      say="${host} does not trust this server's sync key yet: there, cipi sync trust — with the key of cipi sync pubkey here" ;;
        host-key-changed) say="The host key of ${host} is not the one this server knows: if the server was rebuilt, ssh-keygen -R ${host} as root here" ;;
        unreachable)      say="${host}:${port} does not answer over SSH" ;;
        no-cipi)          say="Cipi does not answer on ${host} (not installed, or ${user} cannot run it)" ;;
    esac
    if [[ "$want_json" == "true" ]]; then
        jq -n --argjson ok "$ok" --arg host "$host" --argjson port "$port" --arg user "$user" --arg cipi "$ver" \
            --argjson auto "$stdin_ok" --arg reason "$reason" --arg message "$say" \
            '{ok: $ok, host: $host, port: $port, user: $user, cipi: (if $cipi == "" then null else $cipi end),
              auto_passphrase: $auto, reason: (if $reason == "" then null else $reason end),
              message: (if $message == "" then null else $message end)}'
    elif [[ "$ok" == true ]]; then
        success "${user}@${host}:${port} accepts this server's sync key — Cipi v${ver}"
        [[ "$stdin_ok" == true ]] || warn "Cipi v${ver} there is older than 5.18.0: --auto-passphrase needs it updated"
    else
        error "$say"
    fi
    [[ "$ok" == true ]]
}

_sync_pubkey() {
    parse_args "$@"
    local keyfile="/home/cipi/.ssh/id_ed25519.pub"
    # --raw: the key and nothing else — what a script, or the panel, hands to
    # cipi sync trust --key= on the other server.
    if [[ "${ARG_raw:-}" == "true" ]]; then
        [[ -f "$keyfile" ]] || { error "Server sync key not found at ${keyfile}"; exit 1; }
        head -n 1 "$keyfile"
        return 0
    fi
    if [[ ! -f "$keyfile" ]]; then
        error "Server sync key not found at ${keyfile}"
        echo -e "  ${DIM}Re-run setup or generate manually:${NC}"
        echo -e "  ${CYAN}sudo -u cipi ssh-keygen -t ed25519 -C \"cipi@\$(hostname)\" -f /home/cipi/.ssh/id_ed25519 -N \"\"${NC}"
        exit 1
    fi

    echo ""
    echo -e "  ${BOLD}This server's sync public key:${NC}"
    echo ""
    echo -e "  ${CYAN}$(cat "$keyfile")${NC}"
    echo ""
    echo -e "  ${DIM}Add this key on the remote server with:${NC}"
    echo -e "  ${CYAN}cipi sync trust${NC}"
    echo ""
}

# ── TRUST (add a remote server's sync key to authorized_keys) ─

_sync_trust() {
    panel_access_guard "sync trust --key='<public key>'"
    parse_args "$@"

    local keyfile="/home/cipi/.ssh/authorized_keys"
    local key="${ARG_key:-}"

    echo ""
    echo -e "  ${BOLD}Trust a Remote Server${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo -e "  This adds a remote server's public key so it can"
    echo -e "  connect via ${CYAN}cipi sync push${NC} without a password."
    echo ""
    echo -e "  ${DIM}On the source server, run: cipi sync pubkey${NC}"
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""

    if [[ -z "$key" ]]; then
        echo -en "  ${BOLD}Paste the remote server's public key:${NC} "
        read -r key
    fi

    if [[ -z "$key" ]]; then
        error "No key provided"
        exit 1
    fi

    # Validate format
    if ! echo "$key" | grep -qE '^(ssh-(rsa|ed25519)|ecdsa-sha2-\S+) '; then
        error "Invalid key format. Must start with ssh-rsa, ssh-ed25519, or ecdsa-sha2-*"
        exit 1
    fi

    # One line, and nothing sshd reads as an option in front of the key.
    if [[ "$key" == *$'\n'* || "$key" == *$'\r'* ]] || ! ssh-keygen -l -f /dev/stdin <<< "$key" &>/dev/null; then
        error "Not a public key ssh-keygen can read"
        exit 1
    fi

    # Check for duplicates
    if grep -qF "$key" "$keyfile" 2>/dev/null; then
        warn "Key already trusted"
        exit 0
    fi

    # Append
    echo "$key" >> "$keyfile"
    chown cipi:cipi "$keyfile"
    chmod 600 "$keyfile"

    success "Key added to cipi's authorized_keys"
    echo ""
    echo -e "  ${DIM}The remote server can now run:${NC}"
    local trust_host; trust_host=$(server_ip); [[ -n "$trust_host" ]] || trust_host=$(hostname)
    echo -e "  ${CYAN}cipi sync push <app> --host=${trust_host}${NC}"
    echo ""

    log_action "SYNC TRUST: key added"
    # As strong as cipi ssh add, which always said so: this one said nothing
    # until 6.1.0.
    local fp; fp=$(ssh-keygen -l -f /dev/stdin <<< "$key" 2>/dev/null | awk '{print $2}') || fp=""
    cipi_notify \
        "Another server's key trusted on $(hostname)" \
        "The key of another server was added to the cipi user (cipi sync trust, by $(notify_actor)): that server can sign in here and send apps.\n\nServer: $(hostname)\nFingerprint: ${fp:-?}\nTime: $(notify_now)\n\nNot you? sudo cipi sync untrust --key='<that key>', and sudo cipi ssh list" \
        sync_trust
}

# ── UNTRUST (take a server's sync key back out of authorized_keys) ─

# cipi sync untrust --key="ssh-ed25519 AAAA… cipi@host"
# The other half of `cipi sync trust`: the server whose key this is can no
# longer sign in as cipi here. The line is matched by type and key — the
# comment at the end may differ. Other keys of the file are not touched.
_sync_untrust() {
    parse_args "$@"
    local keyfile="/home/cipi/.ssh/authorized_keys" key="${ARG_key:-}"
    [[ -n "$key" && "$key" != "true" ]] || { error "Usage: cipi sync untrust --key=\"<the public key given to cipi sync trust>\""; exit 1; }
    if ! grep -qE '^(ssh-(rsa|ed25519)|ecdsa-sha2-[^ ]+) [A-Za-z0-9+/=]+( |$)' <<< "$key"; then
        error "Invalid key format. Must start with ssh-rsa, ssh-ed25519, or ecdsa-sha2-*"
        exit 1
    fi
    local kt kb; read -r kt kb _ <<< "$key"
    if [[ ! -f "$keyfile" ]] || ! awk -v t="$kt" -v b="$kb" '{ for (i = 1; i < NF; i++) if ($i == t && $(i + 1) == b) found = 1 } END { exit !found }' "$keyfile"; then
        info "That key is not trusted here: nothing to remove"
        return 0
    fi
    local tmp; tmp=$(mktemp "${keyfile}.XXXXXX") || { error "Could not write next to ${keyfile}"; exit 1; }
    awk -v t="$kt" -v b="$kb" '{ drop = 0; for (i = 1; i < NF; i++) if ($i == t && $(i + 1) == b) drop = 1; if (!drop) print }' "$keyfile" > "$tmp"
    chown cipi:cipi "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$keyfile" || { rm -f "$tmp"; error "Could not rewrite ${keyfile}"; exit 1; }
    success "Key removed from cipi's authorized_keys"
    log_action "SYNC UNTRUST: key removed"
}
