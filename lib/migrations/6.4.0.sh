#!/bin/bash
#############################################
# Cipi Migration 6.4.0
#
#  1. Root of MariaDB or MySQL was let in through the socket only: the
#  connection `cipi credentials` prints, which goes through SSH to
#  127.0.0.1:3306, was refused whatever the password. 'root'@'127.0.0.1' is
#  made with the password root has. One that is there already is somebody's:
#  it is left as it is.
#
#  2. The page cache: the parameters ad platforms add to a link (#685).
#  A link made of tracking parameters only is one cached copy for every click.
#  Google Ads adds gad_source and gad_campaignid next to gclid: they were not
#  on Cipi's list, and one unknown parameter keeps the whole link out, so each
#  of those clicks reached PHP. They are on it now, with gclsrc and the click
#  ids of Snapchat, Reddit, Nextdoor, Taboola, Outbrain, Yandex, Yahoo and
#  Adobe Advertising.
#  Written again, only where they differ:
#   - the maps of the server (conf.d/cipi-cache-maps.conf);
#   - the zone (conf.d/cipi-cache-<app>.conf) of each app with tracking
#     parameters of its own (cipi cache <app> params): it has the server's
#     list in maps of its own, next to the app's.
#  The new files are made aside first. nginx is tested before anything is
#  written (failing already, nothing is) and before it reloads (refused, all
#  of them go back as they were). The cached pages stay. A link is not
#  followed.
#
#  3. The sudo rules of an app that came with `cipi sync import`. The import
#  wrote six of the nine `cipi app create` writes: the app's user could not
#  purge a page of its cache nor read how it is set up (#679), and its webhook
#  deploys ended with no notification and no health check. The missing ones are
#  added to the app's file, which visudo reads first.
#
#  4. auth.json of a WordPress or a Symfony app. `cipi auth create` said it was
#  linked into the releases, and it was not (#681). It is now, where it has
#  credentials in it and the release being served has no auth.json of its own.
#
#  5. cipi-cache-rules, the command an app changes its own cache rules with
#  (cipi cache <app> app-rules on, #684). The self-update that brings 6.4.0 is
#  the one of the release before, whose list of commands does not have it: on
#  every server that updates, it would be missing until the release after.
#
#  Run again, it changes nothing.
#############################################

# Tolerates failure and carries on. A migration that aborts makes self-update
# refuse the whole release and pins the server on the old version.
set -uo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"
# The colours are the cipi binary's; the library prints with them.
: "${RED:=}" "${GREEN:=}" "${YELLOW:=}" "${CYAN:=}" "${DIM:=}" "${BOLD:=}" "${NC:=}"

echo "Migration 6.4.0 — root of the database through an SSH tunnel, the links of ad platforms in the page cache, the sudo rules of imported apps, auth.json..."

# In a shell of its own: what the libraries define or stop at is not this one's.
_root_tcp() {
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" 2>/dev/null && source "${CIPI_LIB}/db.sh" 2>/dev/null \
        || { echo "  WARNING: Cipi's libraries could not be read — nothing changed"; return 0; }
    db_engine_is_installed mariadb >/dev/null 2>&1 || { echo "  No MariaDB or MySQL on this server"; return 0; }
    local pass n cli
    pass=$(db_get_root_password mariadb 2>/dev/null)
    cli=$(db_mysql_client)
    n=$(db_mysql_as_root "$pass" "$cli" -N -B -e "SELECT COUNT(*) FROM mysql.user WHERE User='root' AND Host='127.0.0.1'" 2>/dev/null < /dev/null)
    case "$n" in
        0) ;;
        1) echo "  root at 127.0.0.1 is there already"; return 0 ;;
        *) echo "  WARNING: $(db_mysql_label) did not answer — later: cipi reset db-password, which gives root a new password and lets it in there too"; return 0 ;;
    esac
    if db_mysql_root_tcp_sql "$pass" | db_mysql_as_root "$pass" "$cli" 2>/dev/null; then
        echo "  $(db_mysql_label): root is let in at 127.0.0.1 too, with its password"
    else
        echo "  WARNING: root at 127.0.0.1 could not be made — later: cipi reset db-password, which gives root a new password and lets it in there too"
    fi
}
( _root_tcp ) || true

return_() { exit 0; }

cache_ad_params() (
    set -e
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/common.sh could not be read — maps unchanged"; return_; }
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/cache.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/cache.sh could not be read — maps unchanged"; return_; }

    if [[ -L "$CACHE_MAPS_FILE" ]]; then
        echo "  page cache: ${CACHE_MAPS_FILE} is a link — not followed, left as it is"
        return_
    fi
    if [[ ! -f "$CACHE_MAPS_FILE" ]]; then
        echo "  page cache: no maps on this server (no app had its cache on)"
        return_
    fi

    work=$(mktemp -d 2>/dev/null) || { echo "  WARNING: no temporary folder — maps unchanged"; return_; }
    trap 'rm -rf "$work"' EXIT
    mkdir -p "${work}/new" "${work}/old"

    # Made aside, then compared: what is already current is not written.
    files=()
    maps=$(basename "$CACHE_MAPS_FILE")
    if ! _cache_maps_text > "${work}/new/${maps}" 2>/dev/null; then
        echo "  WARNING: could not make the new maps — left as they are"
        return_
    fi
    cmp -s "${work}/new/${maps}" "$CACHE_MAPS_FILE" || files+=("$maps")

    apps=$(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.page_cache.enabled // false) == true and ((.value.page_cache.params // []) | length) > 0) | .key' 2>/dev/null) || apps=""
    while IFS= read -r app; do
        [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
        zone=$(_cache_zone_file "$app")
        [[ -f "$zone" && ! -L "$zone" ]] || continue
        kind=$(cache_app_kind "$app" 2>/dev/null) || kind=""
        [[ -n "$kind" ]] || continue
        name=$(basename "$zone")
        if ! CACHE_CONF_DIR="${work}/new" _cache_zone_ensure "$app" "$kind" 2>/dev/null || [[ ! -s "${work}/new/${name}" ]]; then
            echo "  WARNING: ${app}: could not make its rules again — left as they are (then: cipi cache ${app} ttl <its ttl>)"
            continue
        fi
        cmp -s "${work}/new/${name}" "$zone" || files+=("$name")
    done <<< "$apps"

    (( ${#files[@]} > 0 )) || { echo "  page cache: the maps are current"; return_; }

    # Broken before anything is written: whatever is written could not be told
    # apart from what was already wrong. Left as it is, as 6.0.0 does.
    if ! nginx -t >/dev/null 2>&1; then
        echo "  WARNING: nginx -t fails before the maps are written — left as they are. Fix nginx, then: cipi cache <app> ttl <its ttl> (for each app whose cache is on)"
        return_
    fi

    for name in "${files[@]}"; do
        cp -p "${CACHE_CONF_DIR}/${name}" "${work}/old/${name}" 2>/dev/null || { echo "  WARNING: ${CACHE_CONF_DIR}/${name} could not be copied aside — nothing changed"; return_; }
    done
    put_back() { local n; for n in "${files[@]}"; do cp -p "${work}/old/${n}" "${CACHE_CONF_DIR}/${n}" 2>/dev/null || true; done; }
    for name in "${files[@]}"; do
        if ! install -m 644 "${work}/new/${name}" "${CACHE_CONF_DIR}/${name}" 2>/dev/null; then
            put_back
            echo "  WARNING: could not write ${CACHE_CONF_DIR}/${name} — everything left as it was"
            return_
        fi
    done

    if nginx -t >/dev/null 2>&1; then
        systemctl reload nginx >/dev/null 2>&1 || true
        echo "  page cache: a link with gad_source, gad_campaignid, ScCid, rdt_cid and the like shares the page's copy, as with gclid"
        CIPI_AUDIT_SCRIPT="cipi self-update (migration 6.4.0)" log_action "MIGRATION 6.4.0: page cache maps (ad parameters)" 2>/dev/null || true
    else
        put_back
        echo "  WARNING: nginx -t refused the new page cache maps — put back as they were (check: nginx -t)"
    fi
    return_
)
( cache_ad_params ) || true

_sudo_rules() {
    local dir="${CIPI_SUDOERS_DIR:-/etc/sudoers.d}" app f tmp n=0 rule add
    [[ -f "${CIPI_CONFIG}/apps.json" ]] || return 0
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" 2>/dev/null || return 0
    while IFS= read -r app; do
        [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
        f="${dir}/cipi-${app}"
        # A file of Cipi's for this app, not one somebody made for something else.
        [[ -f "$f" && ! -L "$f" ]] && grep -qxF "${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi-worker restart ${app}" "$f" || continue
        add=""
        for rule in "cipi-app-notify ${app} *" "cipi health postdeploy ${app} --auto" "cipi-cache-clear ${app}" "cipi-cache-clear ${app} *"; do
            grep -qxF "${app} ALL=(root) NOPASSWD: /usr/local/bin/${rule}" "$f" || add+="${app} ALL=(root) NOPASSWD: /usr/local/bin/${rule}"$'\n'
        done
        [[ -n "$add" ]] || continue
        tmp=$(mktemp) || continue
        { cat "$f"; [[ -z "$(tail -c1 "$f")" ]] || echo; printf '%s' "$add"; } > "$tmp"
        chmod 440 "$tmp"
        if { ! command -v visudo >/dev/null 2>&1 || visudo -c -f "$tmp" >/dev/null 2>&1; } && install -m 440 "$tmp" "$f" 2>/dev/null; then
            echo "  ${app}: the sudo rules the import had left out are there"; n=$((n + 1))
        else
            echo "  WARNING: ${app}: its sudo rules could not be written — left as they were (${f})"
        fi
        rm -f "$tmp"
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]' 2>/dev/null)
    (( n > 0 )) || echo "  The sudo rules of the apps are whole"
}
( _sudo_rules ) || true

_auth_json() {
    local app home
    [[ -f "${CIPI_CONFIG}/apps.json" ]] || return 0
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" 2>/dev/null && source "${CIPI_LIB}/app.sh" 2>/dev/null || return 0
    while IFS= read -r app; do
        [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
        home="${CIPI_HOME_ROOT:-/home}/${app}"
        [[ -f "${home}/shared/auth.json" ]] || continue
        # Linked already (by hand, or there since before): nothing to say.
        app_read "$app" "${home}/.deployer/deploy.php" | grep -q "'auth.json'" && continue
        # {"users": []}, as it was made and never edited, is of no use to a deploy.
        app_read "$app" "${home}/shared/auth.json" | jq -e '[to_entries[] | select(.key != "users") | .value | select(type == "object" and length > 0)] | length > 0' >/dev/null 2>&1 || continue
        if [[ -e "${home}/current/auth.json" ]]; then
            echo "  ${app}: its repository has an auth.json, which the deploys use — ~/shared/auth.json stays unused. To use it instead: sudo cipi auth create ${app} --force"
        elif _auth_recipe_link "$app"; then
            echo "  ${app}: ~/shared/auth.json is linked into the next releases"
        fi
    done < <(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select(.value.framework == "wordpress" or .value.framework == "symfony") | .key' 2>/dev/null)
}
( _auth_json ) || true

_cache_rules_command() {
    local src="${CIPI_LIB}/cipi-cache-rules.sh" dest="${CIPI_BIN_DIR:-/usr/local/bin}/cipi-cache-rules"
    [[ -f "$src" ]] || return 0
    cmp -s "$src" "$dest" && return 0
    # Root's, and nobody else's to write: an app's user runs it through sudo.
    if install -m 755 "$src" "$dest" 2>/dev/null; then
        chown root:root "$dest" 2>/dev/null || true
        echo "  cipi-cache-rules is installed"
    else
        echo "  WARNING: ${dest} could not be written — the next cipi self-update writes it"
    fi
}
( _cache_rules_command ) || true

echo "Migration 6.4.0 complete"
exit 0
