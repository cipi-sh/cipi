#!/bin/bash
#############################################
# Cipi — WordPress: what is installed, its updates with a way back, a door into wp-admin
#
#   cipi wp [list] [--json]
#   cipi wp <app> [status] [--json]
#   cipi wp <app> update [core|plugins|themes|all] [--only=slug,slug] [--no-snapshot] [--json]
#   cipi wp <app> update --db
#   cipi wp <app> snapshots [--json]
#   cipi wp <app> rollback [<id>] [--yes]
#   cipi wp <app> login [--user=<login>] [--json]
#   cipi wp <app> multisite [folders|off] [--json]
#
# For an app that runs WordPress, through WP-CLI (cipi package install
# wp-cli), always as the app's own user.
#
# update. First a snapshot — the database, and the files that are about to
# change (WordPress' own, the plugins, the themes: never the uploads) — then
# the update, then a check: WordPress still loads with every plugin, and its
# home page answers. If not, the snapshot is put back and the command says
# so. `rollback` puts back the last snapshot, or the one named.
#   Only where the files are the site's own. An app whose code comes from
#   Git (a --wordpress app in releases, Bedrock, Radicle, a repository in
#   htdocs) is updated in its repository: here its next deploy would undo
#   the update. For those: the status, `update --db` after a deploy, login.
#
# login. A link that signs one administrator in, once, within a minute. The
# link carries a random value; WordPress keeps only its hash, for 60 seconds,
# and a small must-use plugin that does nothing without it trades it for the
# session. No password is read, changed or shown.
#
# multisite. A network whose sites are folders (example.com/one/) needs nginx
# to take the folder off the addresses of WordPress' own files: without it the
# pages open and wp-admin does not. `folders` writes those rules in the vhost,
# `off` takes them away. WordPress is made a network in its own configuration,
# which is the site's: nothing of it is touched. Sites in sub-domains need no
# rule, only the alias. Kept in apps.json as wp_multisite: folders, or
# folders-wp where WordPress is in the /wp/ of the document root.
#############################################

[[ -z "${WP_DIR:-}" ]]       && readonly WP_DIR="/var/lib/cipi/wp"
[[ -z "${WP_HOME_ROOT:-}" ]] && readonly WP_HOME_ROOT="/home"
[[ -z "${WP_KEEP:-}" ]]      && readonly WP_KEEP=5
[[ -z "${WP_CONNECT:-}" ]]   && readonly WP_CONNECT="127.0.0.1"
[[ -z "${WP_HTTPS_PORT:-}" ]] && readonly WP_HTTPS_PORT="443"
[[ -z "${WP_HTTP_PORT:-}" ]] && readonly WP_HTTP_PORT="80"

declare -f fw_wp_core_dir >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"

_wp_app_ok() { [[ "${1:-}" =~ ^[a-z][a-z0-9]{2,31}$ ]]; }
_wp_bin() { command -v wp 2>/dev/null || true; }
_wp_is_json() { [[ " $* " == *" --json "* ]]; }

# The folder WordPress' own files are in (wp-load.php), or nothing.
wp_core_dir() {   # <app>
    local app="$1" home="${WP_HOME_ROOT}/${1}" d c
    d=$(app_get "$app" docroot 2>/dev/null || true); d="${d#/}"; d="${d%/}"
    local -a cands=()
    if [[ "$(app_framework "$app")" == "wordpress" ]]; then
        c=$(fw_wp_core_dir "$d"); cands=("${home}/current${c:+/$c}")
    else
        cands=("${home}/htdocs${d:+/$d}" "${home}/htdocs${d:+/$d}/wp" "${home}/current${d:+/$d}")
    fi
    for c in "${cands[@]}"; do
        if app_as "$app" test -f "${c}/wp-load.php" 2>/dev/null; then printf '%s\n' "$c"; return 0; fi
    done
    return 1
}
wp_is_wordpress() { [[ "$(app_get "$1" runtime 2>/dev/null || true)" != "node" ]] && wp_core_dir "$1" >/dev/null 2>&1; }

# git: the code comes from a repository, updates belong there. files: the site's own files.
wp_managed() {   # <app>
    if [[ -n "$(app_framework "$1")" || -n "$(app_get "$1" repository 2>/dev/null || true)" ]]; then echo git; return 0; fi
    local core; core=$(wp_core_dir "$1") || { echo files; return 0; }
    # Bedrock and the like: WordPress in a folder of its own, installed by Composer.
    if app_as "$1" test -f "$(dirname -- "$core")/composer.json" 2>/dev/null && [[ "$(basename -- "$core")" == wp ]]; then echo git; else echo files; fi
}

_wp() {   # <app> <wp-cli arguments…> — as the app's user, on its WordPress
    local app="$1" core; shift
    core=$(wp_core_dir "$app") || return 1
    app_as "$app" "$(_wp_bin)" --path="$core" --no-color "$@"
}

_wp_need() {   # <app> — a WordPress app, and WP-CLI
    _wp_app_ok "${1:-}" && app_exists "$1" || { error "App '${1:-}' not found"; exit 1; }
    wp_is_wordpress "$1" || { error "'${1}' does not run WordPress (no wp-load.php where it is served from)"; exit 1; }
    [[ -n "$(_wp_bin)" ]] || { error "WP-CLI is not installed: cipi package install wp-cli"; exit 1; }
}

_wp_json() { local out; out=$("$@" 2>/dev/null) || true; jq -c . <<< "${out:-[]}" 2>/dev/null || echo '[]'; }

wp_status_json() {   # <app>
    local app="$1" ver="" core='[]' plugins='[]' themes='[]' url="" n=0
    if [[ -n "$(_wp_bin)" ]]; then
        ver=$(_wp "$app" core version --skip-plugins --skip-themes 2>/dev/null | head -1 || true)
        core=$(_wp_json _wp "$app" core check-update --skip-plugins --skip-themes --format=json)
        plugins=$(_wp_json _wp "$app" plugin list --skip-plugins --skip-themes --format=json --fields=name,status,version,update,update_version)
        themes=$(_wp_json _wp "$app" theme list --skip-plugins --skip-themes --format=json --fields=name,status,version,update,update_version)
        url=$(_wp "$app" option get siteurl --skip-plugins --skip-themes 2>/dev/null | head -1 || true)
    fi
    [[ -d "${WP_DIR}/${app}" ]] && n=$(find "${WP_DIR}/${app}" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l | tr -d ' ')
    jq -n --arg a "$app" --arg v "$ver" --arg m "$(wp_managed "$app")" --arg u "$url" --argjson c "$core" --argjson p "$plugins" --argjson t "$themes" --argjson n "${n:-0}" \
        --argjson cli "$([[ -n "$(_wp_bin)" ]] && echo true || echo false)" --arg d "$(app_get "$app" domain)" \
        '{app: $a, domain: $d, wordpress: true, wp_cli: $cli, version: (if $v == "" then null else $v end), managed: $m, site_url: (if $u == "" then null else $u end),
          core_update: (if ($c | length) > 0 then {version: $c[0].version, type: ($c[0].update_type // null)} else null end),
          plugins: $p, themes: $t,
          updates: ((if ($c | length) > 0 then 1 else 0 end) + ([$p[] | select(.update == "available")] | length) + ([$t[] | select(.update == "available")] | length)),
          can_update: ($m == "files"), snapshots: $n}'
}

_wp_status() {
    local app="$1"; shift
    _wp_need "$app"
    local j; j=$(wp_status_json "$app")
    if _wp_is_json "$@"; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}WordPress — ${app}${NC}  ${DIM}$(jq -r '.site_url // .domain' <<< "$j")${NC}"
    printf "  %-10s %s\n" "Version" "$(jq -r '(.version // "?") + (if .core_update then "  → \(.core_update.version) is out (\(.core_update.type // "update"))" else "  (up to date)" end)' <<< "$j")" \
        "Plugins" "$(jq -r '"\(.plugins | length) installed, \([.plugins[] | select(.status == "active" or .status == "active-network")] | length) active, \([.plugins[] | select(.update == "available")] | length) with an update"' <<< "$j")" \
        "Themes" "$(jq -r '"\(.themes | length) installed, \([.themes[] | select(.update == "available")] | length) with an update"' <<< "$j")" \
        "Code" "$(jq -r 'if .managed == "git" then "from Git: updated in the repository, then deployed" else "the site'"'"'s own files: cipi wp \(.app) update" end' <<< "$j")"
    jq -r '(.plugins[] | select(.update == "available") | "    plugin  \(.name)  \(.version) → \(.update_version)"), (.themes[] | select(.update == "available") | "    theme   \(.name)  \(.version) → \(.update_version)")' <<< "$j"
    echo -e "  ${DIM}$(jq -r '"\(.snapshots) snapshot(s) kept"' <<< "$j") · cipi wp ${app} login${NC}\n"
}

_wp_list() {
    local rows='[]' a
    while IFS= read -r a; do
        _wp_app_ok "$a" || continue
        wp_is_wordpress "$a" || continue
        rows=$(jq -c --argjson s "$(wp_status_json "$a" | jq -c '{app, domain, version, managed, updates, core_update, can_update, snapshots}')" '. + [$s]' <<< "$rows")
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]?' 2>/dev/null || true)
    if _wp_is_json "$@"; then jq -n --argjson a "$rows" --argjson c "$([[ -n "$(_wp_bin)" ]] && echo true || echo false)" '{wp_cli: $c, apps: $a}'; return 0; fi
    [[ -n "$(_wp_bin)" ]] || warn "WP-CLI is not installed — versions and updates are not known: cipi package install wp-cli"
    echo ""
    printf "  %-16s %-10s %-9s %-8s %s\n" "APP" "VERSION" "UPDATES" "CODE" "DOMAIN"
    jq -r '.[] | [.app, (.version // "?"), (.updates | tostring), .managed, .domain] | @tsv' <<< "$rows" | while IFS=$'\t' read -r a v u m d; do printf "  %-16s %-10s %-9s %-8s %s\n" "$a" "$v" "$u" "$m" "$d"; done
    echo ""
}

# ── snapshots ────────────────────────────────────────────────
_wp_snap_dir() { echo "${WP_DIR}/${1}"; }

# The folders of WordPress an update of <what> changes, relative to its own folder.
_wp_snapshot_paths() {   # <core dir> <core|plugins|themes|all>
    local core="$1" what="$2" p
    case "$what" in core|all) for p in wp-admin wp-includes; do [[ -d "${core}/${p}" ]] && echo "$p"; done
                              ( cd "$core" 2>/dev/null && ls -1 -- *.php 2>/dev/null | grep -v '^wp-config\.php$' ) || true ;; esac
    case "$what" in plugins|all) [[ -d "${core}/wp-content/plugins" ]] && echo "wp-content/plugins" ;; esac
    case "$what" in themes|all)  [[ -d "${core}/wp-content/themes" ]] && echo "wp-content/themes" ;; esac
    return 0
}

wp_snapshot() {   # <app> <core|plugins|themes|all> <reason> → its id
    local app="$1" what="$2" why="$3" core id d paths
    core=$(wp_core_dir "$app") || return 1
    id=$(date -u +%Y%m%d-%H%M%S); d="$(_wp_snap_dir "$app")/${id}"
    while [[ -e "$d" ]]; do id="${id}x"; d="$(_wp_snap_dir "$app")/${id}"; done
    install -d -m 700 "$WP_DIR" "$(_wp_snap_dir "$app")" "$d" || return 1
    # The database, as WordPress reaches it; the files, read as the app's own user.
    if ! _wp "$app" db export - --skip-plugins --skip-themes --add-drop-table 2>/dev/null | gzip -c > "${d}/db.sql.gz" || [[ ! -s "${d}/db.sql.gz" || "$(gzip -dc "${d}/db.sql.gz" 2>/dev/null | head -c 1 | wc -c)" == 0 ]]; then
        rm -rf "${d:?}"; return 2
    fi
    mapfile -t paths < <(app_as "$app" /bin/bash -c "$(declare -f _wp_snapshot_paths)"$'\n''_wp_snapshot_paths "$@"' _ "$core" "$what")
    if (( ${#paths[@]} > 0 )); then
        app_as "$app" tar -C "$core" -czf - -- "${paths[@]}" > "${d}/files.tar.gz" 2>/dev/null || { rm -rf "${d:?}"; return 3; }
    fi
    jq -n --arg id "$id" --arg a "$app" --arg w "$what" --arg r "$why" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg v "$(_wp "$app" core version --skip-plugins --skip-themes 2>/dev/null | head -1 || true)" \
        --argjson paths "$(printf '%s\n' "${paths[@]}" | jq -Rnc '[inputs | select(length > 0)]')" --argjson db "$(stat -c %s "${d}/db.sql.gz")" --argjson files "$(stat -c %s "${d}/files.tar.gz" 2>/dev/null || echo 0)" \
        '{id: $id, app: $a, what: $w, reason: $r, at: $at, version: $v, paths: $paths, db_bytes: $db, files_bytes: $files}' > "${d}/meta.json"
    chmod 600 "${d}"/* 2>/dev/null || true
    # The oldest go: WP_KEEP are kept.
    local old; while IFS= read -r old; do [[ -n "$old" && "$old" == "$(_wp_snap_dir "$app")/"* ]] && rm -rf "${old:?}"; done \
        < <(find "$(_wp_snap_dir "$app")" -mindepth 1 -maxdepth 1 -type d | sort | head -n "-${WP_KEEP}")
    echo "$id"
}

wp_snapshots_json() {   # <app>
    local d out='[]' f; d=$(_wp_snap_dir "$1")
    while IFS= read -r f; do [[ -f "${f}/meta.json" ]] && out=$(jq -c --slurpfile m "${f}/meta.json" '. + $m' <<< "$out"); done < <(find "$d" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort -r)
    printf '%s\n' "$out"
}

wp_restore() {   # <app> <id> — the files of the snapshot as they were, then its database
    local app="$1" id="$2" core d tmp p
    [[ "$id" =~ ^[0-9]{8}-[0-9]{6}x*$ ]] || return 1
    d="$(_wp_snap_dir "$app")/${id}"; [[ -f "${d}/meta.json" && -s "${d}/db.sql.gz" ]] || return 1
    core=$(wp_core_dir "$app") || return 1
    if [[ -s "${d}/files.tar.gz" ]]; then
        tmp="${core}/.cipi-restore-${id}"
        app_as "$app" rm -rf -- "$tmp" 2>/dev/null || true
        app_as "$app" mkdir -m 700 -- "$tmp" || return 2
        app_as "$app" tar -C "$tmp" -xzf - < "${d}/files.tar.gz" || { app_as "$app" rm -rf -- "$tmp"; return 2; }
        # A folder is put back whole — what the update added goes; a file at the root is copied over.
        while IFS= read -r p; do
            [[ -n "$p" && "$p" != /* && "$p" != *..* ]] || continue
            if app_as "$app" test -d "${tmp}/${p}"; then
                app_as "$app" /bin/bash -c 'set -e; rm -rf -- "$2.cipi-old"; [[ -e "$2" ]] && mv -- "$2" "$2.cipi-old"; mv -- "$1" "$2"; rm -rf -- "$2.cipi-old"' _ "${tmp}/${p}" "${core}/${p}" || { app_as "$app" rm -rf -- "$tmp"; return 2; }
            elif app_as "$app" test -f "${tmp}/${p}"; then
                app_as "$app" cp -f -- "${tmp}/${p}" "${core}/${p}" || true
            fi
        done < <(jq -r '.paths[]' "${d}/meta.json")
        app_as "$app" rm -rf -- "$tmp" 2>/dev/null || true
    fi
    gzip -dc "${d}/db.sql.gz" | _wp "$app" db import - --skip-plugins --skip-themes >/dev/null 2>&1 || return 3
    _wp "$app" cache flush --skip-plugins --skip-themes >/dev/null 2>&1 || true
    return 0
}

# Does WordPress still stand? It loads with every plugin and theme, and its home page answers.
wp_healthy() {   # <app>
    local app="$1" out domain code scheme port
    out=$(_wp "$app" eval 'echo "cipi-ok";' 2>/dev/null || true)
    [[ "$out" == *cipi-ok* ]] || { echo "WordPress no longer loads with its plugins and theme (wp eval)"; return 1; }
    domain=$(app_get "$app" domain); [[ "$domain" =~ ^[A-Za-z0-9.-]+$ ]] || return 0
    if app_tls_files "$app" >/dev/null 2>&1; then scheme=https; port="$WP_HTTPS_PORT"; else scheme=http; port="$WP_HTTP_PORT"; fi
    code=$(curl -s -k --noproxy '*' -o /dev/null -w '%{http_code}' --max-time 30 -A "cipi-wp-check" --resolve "${domain}:${port}:${WP_CONNECT}" "${scheme}://${domain}:${port}/" 2>/dev/null || echo 000)
    [[ "$code" =~ ^[0-9]{3}$ ]] && (( 10#$code >= 500 )) && { echo "its home page answers ${code}"; return 1; }
    return 0
}

_wp_after_change() {   # <app> — what was cached is of before
    _wp "$1" cache flush --skip-plugins --skip-themes >/dev/null 2>&1 || true
    if [[ -f "${CIPI_LIB}/cache.sh" ]]; then
        declare -f cache_clear >/dev/null 2>&1 || source "${CIPI_LIB}/cache.sh" 2>/dev/null || true
        declare -f cache_enabled >/dev/null 2>&1 && cache_enabled "$1" && { cache_clear "$1" >/dev/null 2>&1 || true; }
    fi
    return 0
}

_wp_update() {
    local app="$1"; shift
    _wp_need "$app"
    local what="all" a
    for a in "$@"; do case "$a" in core|plugins|themes|all) what="$a" ;; esac; done
    unset ARG_only ARG_no_snapshot ARG_db 2>/dev/null || true; parse_args "$@"
    if [[ "${ARG_db:-}" == true ]]; then
        local o; o=$(_wp "$app" core update-db 2>&1) || { error "wp core update-db failed: ${o:0:300}"; exit 1; }
        log_action "WORDPRESS: ${app} database updated to its code's version"
        success "The database of '${app}' is at the version of its code — ${o##*$'\n'}"; return 0
    fi
    if [[ "$(wp_managed "$app")" == git ]]; then
        error "The code of '${app}' comes from Git: an update made here is undone by its next deploy."
        echo -e "  Update WordPress, its plugins and themes in the repository (composer update, or the files themselves), deploy, then: ${CYAN}cipi wp ${app} update --db${NC}" >&2
        exit 1
    fi
    local only="${ARG_only:-}"
    [[ -z "$only" || "$only" =~ ^[A-Za-z0-9_,-]{1,500}$ ]] || { error "--only is plugin or theme names with commas: --only=akismet,woocommerce"; exit 1; }
    local st plugins themes core_to snap="" why rc=0
    st=$(wp_status_json "$app")
    core_to=$(jq -r '.core_update.version // ""' <<< "$st")
    plugins=$(jq -r --arg o "$only" '[.plugins[] | select(.update == "available") | .name as $n | select($o == "" or ((","+$o+",") | contains(","+$n+","))) | $n] | join(" ")' <<< "$st")
    themes=$(jq -r --arg o "$only" '[.themes[] | select(.update == "available") | .name as $n | select($o == "" or ((","+$o+",") | contains(","+$n+","))) | $n] | join(" ")' <<< "$st")
    [[ "$what" == plugins || "$what" == themes || -n "$only" ]] && core_to=""
    [[ "$what" == core || "$what" == themes ]] && plugins=""
    [[ "$what" == core || "$what" == plugins ]] && themes=""
    if [[ -z "$core_to" && -z "$plugins" && -z "$themes" ]]; then
        _wp_is_json "$@" && { jq -n --arg a "$app" '{app: $a, ok: true, updated: {core: null, plugins: [], themes: []}, snapshot: null, rolled_back: false}'; return 0; }
        info "Nothing to update in '${app}'$([[ -n "$only" ]] && echo " among: ${only}" || true)"; return 0
    fi
    local scope="all"; [[ -z "$core_to" && -z "$themes" ]] && scope=plugins; [[ -z "$core_to" && -z "$plugins" ]] && scope=themes; [[ -n "$core_to" && -z "$plugins" && -z "$themes" ]] && scope=core
    if [[ "${ARG_no_snapshot:-}" != true ]]; then
        _wp_is_json "$@" || step "A snapshot of '${app}' first (the database, and the files about to change)..."
        snap=$(wp_snapshot "$app" "$scope" "before an update") || { error "The snapshot could not be made — nothing is updated (the database could not be exported, or its files not read). To go on without a way back: --no-snapshot"; exit 1; }
    fi
    local before; before=$(jq -c '{version, plugins: [.plugins[] | {name, version}], themes: [.themes[] | {name, version}]}' <<< "$st")
    local log=""
    if [[ -n "$core_to" ]]; then _wp_is_json "$@" || step "WordPress → ${core_to}..."; log+=$(_wp "$app" core update 2>&1) || rc=1; _wp "$app" core update-db >/dev/null 2>&1 || true; fi
    # shellcheck disable=SC2086
    if [[ -n "$plugins" && $rc == 0 ]]; then _wp_is_json "$@" || step "Plugins: ${plugins}..."; log+=$'\n'$(_wp "$app" plugin update $plugins 2>&1) || rc=1; fi
    # shellcheck disable=SC2086
    if [[ -n "$themes" && $rc == 0 ]]; then _wp_is_json "$@" || step "Themes: ${themes}..."; log+=$'\n'$(_wp "$app" theme update $themes 2>&1) || rc=1; fi
    if (( rc == 0 )); then why=$(wp_healthy "$app") || rc=2; else why="WP-CLI stopped: $(tail -n 2 <<< "$log" | tr '\n' ' ')"; fi
    if (( rc != 0 )); then
        local back=false
        if [[ -n "$snap" ]] && wp_restore "$app" "$snap"; then back=true; fi
        _wp_after_change "$app"
        log_action "WORDPRESS: ${app} update failed (${why})$([[ "$back" == true ]] && echo ", snapshot ${snap} put back" || true)"
        declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "WordPress update failed: ${app} on $(hostname)" "An update of ${app} did not hold: ${why}.\n\n$([[ "$back" == true ]] && echo "The snapshot taken before it (${snap}) was put back: the site is as it was." || echo "No snapshot could be put back: look at the site now.")\n\nAsked: ${core_to:+WordPress ${core_to} }${plugins:+plugins ${plugins} }${themes:+themes ${themes}}" wp_update_fail || true
        if _wp_is_json "$@"; then jq -n --arg a "$app" --arg w "$why" --arg s "$snap" --argjson b "$back" '{app: $a, ok: false, reason: $w, snapshot: (if $s == "" then null else $s end), rolled_back: $b}'; exit 1; fi
        error "The update of '${app}' did not hold: ${why}"
        if [[ "$back" == true ]]; then echo -e "  The snapshot taken before it (${snap}) is put back: the site is as it was." >&2; else echo -e "  ${RED}Nothing could be put back${NC} — look at the site now$([[ -n "$snap" ]] && echo ": cipi wp ${app} rollback ${snap}" || true)" >&2; fi
        exit 1
    fi
    _wp_after_change "$app"
    local after updated
    after=$(wp_status_json "$app")
    updated=$(jq -n --argjson b "$before" --argjson a "$after" '
        {core: (if $b.version != $a.version then {from: $b.version, to: $a.version} else null end),
         plugins: [$a.plugins[] | . as $p | ($b.plugins[] | select(.name == $p.name)) as $o | select($o.version != $p.version) | {name: $p.name, from: $o.version, to: $p.version}],
         themes: [$a.themes[] | . as $p | ($b.themes[] | select(.name == $p.name)) as $o | select($o.version != $p.version) | {name: $p.name, from: $o.version, to: $p.version}]}')
    log_action "WORDPRESS: ${app} updated — $(jq -r '[(if .core then "WordPress \(.core.from) → \(.core.to)" else empty end), (.plugins[] | "\(.name) \(.from) → \(.to)"), (.themes[] | "\(.name) \(.from) → \(.to)")] | join(", ")' <<< "$updated")${snap:+ (snapshot ${snap})}"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "WordPress updated: ${app} on $(hostname)" "Updated on ${app}:\n\n$(jq -r '[(if .core then "  WordPress \(.core.from) → \(.core.to)" else empty end), (.plugins[] | "  plugin \(.name) \(.from) → \(.to)"), (.themes[] | "  theme \(.name) \(.from) → \(.to)")] | join("\n")' <<< "$updated")\n\nIt still loads and its home page answers.${snap:+ To go back: cipi wp ${app} rollback ${snap}}" wp_update || true
    if _wp_is_json "$@"; then jq -n --arg a "$app" --argjson u "$updated" --arg s "$snap" '{app: $a, ok: true, updated: $u, snapshot: (if $s == "" then null else $s end), rolled_back: false}'; return 0; fi
    success "'${app}' is updated, still loads, and its home page answers:"
    jq -r '(if .core then "    WordPress  \(.core.from) → \(.core.to)" else empty end), (.plugins[] | "    plugin     \(.name)  \(.from) → \(.to)"), (.themes[] | "    theme      \(.name)  \(.from) → \(.to)")' <<< "$updated"
    [[ -n "$snap" ]] && echo -e "  ${DIM}To go back: cipi wp ${app} rollback ${snap}${NC}"
    return 0
}

_wp_snapshots() {
    local app="$1"; shift
    _wp_app_ok "$app" && app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    local j; j=$(wp_snapshots_json "$app")
    if _wp_is_json "$@"; then jq --arg a "$app" '{app: $a, snapshots: .}' <<< "$j"; return 0; fi
    echo ""
    [[ "$(jq 'length' <<< "$j")" == 0 ]] && { echo -e "  No snapshot of '${app}': one is taken before each update.\n"; return 0; }
    printf "  %-17s %-21s %-9s %-10s %s\n" "SNAPSHOT" "WHEN" "OF" "VERSION" "SIZE"
    jq -r '.[] | [.id, .at, .what, .version, (((.db_bytes + .files_bytes) / 1048576 * 10 | round / 10 | tostring) + " MB")] | @tsv' <<< "$j" | while IFS=$'\t' read -r i at w v s; do printf "  %-17s %-21s %-9s %-10s %s\n" "$i" "$at" "$w" "$v" "$s"; done
    echo -e "\n  ${DIM}cipi wp ${app} rollback [<snapshot>]${NC}\n"
}

_wp_rollback() {
    local app="$1"; shift
    _wp_need "$app"
    local id="" a
    for a in "$@"; do [[ "$a" != --* && -z "$id" ]] && id="$a"; done
    unset ARG_yes 2>/dev/null || true; parse_args "$@"
    [[ -n "$id" ]] || id=$(wp_snapshots_json "$app" | jq -r '.[0].id // ""')
    [[ -n "$id" ]] || { error "No snapshot of '${app}' to go back to"; exit 1; }
    [[ "$id" =~ ^[0-9]{8}-[0-9]{6}x*$ && -f "$(_wp_snap_dir "$app")/${id}/meta.json" ]] || { error "No snapshot ${id} — cipi wp ${app} snapshots"; exit 1; }
    local meta; meta=$(cat "$(_wp_snap_dir "$app")/${id}/meta.json")
    if [[ "${ARG_yes:-}" != true ]]; then
        [[ -t 0 ]] || { error "This puts back the database of '${app}' as it was at $(jq -r .at <<< "$meta") — what was written since (orders, comments, posts) is lost. --yes to go ahead"; exit 1; }
        echo -e "  ${YELLOW}The database of '${app}' goes back to $(jq -r .at <<< "$meta"): what was written since (orders, comments, posts) is lost.${NC}"
        confirm "Put snapshot ${id} back?" || { info "Left as it is"; return 0; }
    fi
    # What is there now is kept too: going back can itself be undone.
    local now; now=$(wp_snapshot "$app" "$(jq -r .what <<< "$meta")" "before going back to ${id}" 2>/dev/null || true)
    wp_restore "$app" "$id" || { error "Snapshot ${id} could not be put back$([[ -n "$now" ]] && echo " — what was there is in snapshot ${now}" || true)"; exit 1; }
    _wp_after_change "$app"
    log_action "WORDPRESS: ${app} rolled back to snapshot ${id}"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "WordPress rolled back: ${app} on $(hostname)" "${app} was put back to its snapshot of $(jq -r .at <<< "$meta") (WordPress $(jq -r .version <<< "$meta")).${now:+\n\nWhat was there before is snapshot ${now}.}" wp_update || true
    if _wp_is_json "$@"; then jq -n --arg a "$app" --arg i "$id" --arg n "$now" '{app: $a, restored: $i, previous: (if $n == "" then null else $n end)}'; return 0; fi
    success "'${app}' is back to its snapshot of $(jq -r .at <<< "$meta") (WordPress $(jq -r .version <<< "$meta"))${now:+ — what was there is snapshot ${now}}"
}

# ── a door into wp-admin ─────────────────────────────────────
_wp_login_plugin() {
    cat <<'PHP'
<?php
/*
 * Cipi one-time login (cipi wp <app> login). Without a value Cipi stored
 * seconds ago it does nothing: the link carries a random value, WordPress
 * holds only its SHA-256, for one minute, and gives it up at its first use.
 */
add_action('init', function () {
    if (empty($_GET['cipi-login']) || !is_string($_GET['cipi-login']) || !preg_match('/^[a-f0-9]{64}$/', $_GET['cipi-login'])) {
        return;
    }
    nocache_headers();
    $key = 'cipi_login_' . hash('sha256', $_GET['cipi-login']);
    $login = get_transient($key);
    delete_transient($key);
    $user = is_string($login) && $login !== '' ? get_user_by('login', $login) : false;
    if (!$user) {
        wp_die('This login link has expired or was used already. Ask Cipi for a new one.', 'Cipi', array('response' => 403));
    }
    wp_set_current_user($user->ID);
    wp_set_auth_cookie($user->ID, false, is_ssl());
    do_action('wp_login', $user->user_login, $user);
    wp_safe_redirect(admin_url());
    exit;
}, 1);
PHP
}

_wp_login() {
    local app="$1"; shift
    _wp_need "$app"
    unset ARG_user 2>/dev/null || true; parse_args "$@"
    local user="${ARG_user:-}" content mu token hash url
    if [[ -n "$user" ]]; then
        [[ "$user" =~ ^[A-Za-z0-9_.@\ -]{1,60}$ ]] || { error "--user is a login name of the site"; exit 1; }
        [[ "$(_wp "$app" user get "$user" --field=roles --skip-plugins --skip-themes 2>/dev/null || true)" == *administrator* ]] || { error "'${user}' is not an administrator of '${app}' (wp user list --role=administrator)"; exit 1; }
    else
        user=$(_wp "$app" user list --role=administrator --field=user_login --number=1 --orderby=ID --order=ASC --skip-plugins --skip-themes 2>/dev/null | head -1 || true)
        [[ -n "$user" ]] || { error "'${app}' has no administrator to sign in as"; exit 1; }
    fi
    content=$(_wp "$app" eval 'echo WP_CONTENT_DIR;' --skip-plugins --skip-themes 2>/dev/null | head -1 || true)
    [[ "$content" == /* ]] || content="$(wp_core_dir "$app")/wp-content"
    mu="${content}/mu-plugins"
    app_as "$app" mkdir -p -- "$mu" 2>/dev/null || { error "Could not make ${mu} as '${app}'"; exit 1; }
    _wp_login_plugin | app_as "$app" /bin/bash -c 'umask 022; cat > "$1.tmp.$$" && mv -f -- "$1.tmp.$$" "$1"' _ "${mu}/cipi-login.php" || { error "Could not write the login helper in ${mu}"; exit 1; }
    token=$(openssl rand -hex 32 2>/dev/null) && [[ "$token" =~ ^[a-f0-9]{64}$ ]] || { error "No random value could be made (openssl)"; exit 1; }
    hash=$(printf '%s' "$token" | sha256sum | cut -d' ' -f1)
    _wp "$app" transient set "cipi_login_${hash}" "$user" 60 --skip-plugins --skip-themes >/dev/null 2>&1 || { error "WordPress did not keep the login (wp transient set)"; exit 1; }
    url="$(_wp "$app" option get home --skip-plugins --skip-themes 2>/dev/null | head -1 || true)"; [[ "$url" == http* ]] || url="https://$(app_get "$app" domain)"
    url="${url%/}/?cipi-login=${token}"
    log_action "WORDPRESS: ${app} one-time login link made for ${user}"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "WordPress login link: ${app} on $(hostname)" "A one-time link into wp-admin of ${app} was made, as ${user}. It works once, for one minute." wp_login_link || true
    if _wp_is_json "$@"; then jq -n --arg a "$app" --arg u "$user" --arg url "$url" '{app: $a, user: $u, url: $url, expires_in: 60, once: true}'; return 0; fi
    echo -e "\n  ${BOLD}${url}${NC}\n"
    echo -e "  Signs in as ${BOLD}${user}${NC}, once, within a minute. No password was read or changed.\n"
}

_wp_multisite() {
    local app="$1" want="" cur new core a json=false; shift
    for a in "$@"; do case "$a" in --json) json=true ;; *) [[ -z "$want" ]] && want="$a" || want="?" ;; esac; done
    # A --wordpress app is one before its first deploy too.
    [[ "$(app_framework "$app")" == "wordpress" ]] || wp_is_wordpress "$app" || { error "'${app}' does not run WordPress (no wp-load.php where it is served from)"; exit 1; }
    cur=$(app_get "$app" wp_multisite)
    case "$want" in
        "") new="$cur" ;;
        folders)
            new=folders
            core=$(wp_core_dir "$app" 2>/dev/null || true)
            if fw_wp_reads_dotenv "$(app_get "$app" docroot)" || [[ "$(basename -- "${core:-/}")" == wp ]]; then new=folders-wp; fi
            ;;
        off) new="" ;;
        *) error "Use: cipi wp ${app} multisite [folders|off] [--json]"; exit 1 ;;
    esac
    if [[ "$new" != "$cur" ]]; then
        declare -f _create_nginx_vhost >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
        if [[ -n "$new" ]]; then app_set "$app" wp_multisite "$new"; else app_unset "$app" wp_multisite; fi
        _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
        if ! reload_nginx; then
            if [[ -n "$cur" ]]; then app_set "$app" wp_multisite "$cur"; else app_unset "$app" wp_multisite; fi
            _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)" || true
            reload_nginx || true
            error "nginx refused the vhost — nothing changed"
            exit 1
        fi
        log_action "WORDPRESS: ${app} multisite ${want}"
    fi
    if [[ "$json" == true ]]; then
        jq -n --arg a "$app" --arg m "${new%%-*}" --argjson c "$([[ "$new" != "$cur" ]] && echo true || echo false)" '{app: $a, multisite: (if $m == "" then null else $m end), changed: $c}'
        return 0
    fi
    if [[ -n "$new" && -n "$want" ]]; then
        success "'${app}': the sites of its network in folders have WordPress' own addresses — /<site>/wp-admin/, /<site>/wp-login.php"
        echo -e "  ${DIM}WordPress is made a network in its own configuration (SUBDOMAIN_INSTALL set to false).${NC}"
        [[ -z "$(vault_read apps.json 2>/dev/null | jq -r --arg a "$app" '.[$a].shield // empty')" ]] \
            || echo -e "  ${DIM}A rule of cipi shield on /wp-admin/* or /wp-login.php is for every site: write it without the site's folder.${NC}"
    elif [[ -n "$want" ]]; then
        success "'${app}': no rules for a network in folders"
    elif [[ -n "$new" ]]; then
        echo -e "  '${app}': rules for a network in folders are on  ${DIM}— cipi wp ${app} multisite off${NC}"
    else
        echo -e "  '${app}': no rules for a network in folders  ${DIM}— cipi wp ${app} multisite folders. Sites in sub-domains need none${NC}"
    fi
}

wp_remove_app() {   # <app> — its snapshots go with it
    _wp_app_ok "${1:-}" || return 0
    rm -rf "${WP_DIR:?}/${1}" 2>/dev/null || true
    return 0
}

wp_command() {
    local first="${1:-list}"
    case "$first" in list|--json) [[ "$first" == list ]] && shift || true; _wp_list "$@"; return 0 ;; esac
    local app="$first"; shift
    _wp_app_ok "$app" && app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    local sub="${1:-status}"; [[ "$sub" == --* ]] && sub=status || { [[ $# -gt 0 ]] && shift; }
    case "$sub" in
        status)    _wp_status "$app" "$@" ;;
        update)    _wp_update "$app" "$@" ;;
        snapshots) _wp_snapshots "$app" "$@" ;;
        rollback)  _wp_rollback "$app" "$@" ;;
        login)     _wp_login "$app" "$@" ;;
        multisite) _wp_multisite "$app" "$@" ;;
        *) error "Use: cipi wp <app> status | update [core|plugins|themes|all] [--only=] | update --db | snapshots | rollback [<id>] | login [--user=] | multisite [folders|off]"; exit 1 ;;
    esac
}
