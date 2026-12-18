#!/bin/bash
# Stands in for WP-CLI in tests/verify-wp.sh. A "WordPress" here is a folder:
#   <core>/wp-includes/version.txt                 the version of WordPress
#   <core>/wp-content/{plugins,themes}/<name>/version.txt  (and "status")
# what has an update is in ../stub/available.json beside this script, the
# database is ../stub/db.sql, transients are ../stub/transients. An update
# writes the new version, adds a file, and adds a line to the database — so a
# rollback has something of each to put back. ../stub/break makes the plugin
# updated last fatal: `wp eval` then fails, as WordPress would.
stub="$(dirname "$0")/../stub"
printf 'wp %s\n' "$*" >> "${stub}/calls.log"
core=""; args=()
for a in "$@"; do
    case "$a" in --path=*) core="${a#--path=}" ;; --no-color|--skip-plugins|--skip-themes) ;; *) args+=("$a") ;; esac
done
set -- "${args[@]}"
[[ -f "${core}/wp-load.php" ]] || { echo "Error: This does not seem to be a WordPress installation." >&2; exit 1; }
avail() { jq -r "$1 // empty" "${stub}/available.json" 2>/dev/null; }
list() {   # plugins|themes
    local d out='[]' n v s nv
    for d in "${core}/wp-content/$1"/*/; do
        [[ -d "$d" ]] || continue
        n=$(basename "$d"); v=$(cat "${d}version.txt" 2>/dev/null); s=$(cat "${d}status" 2>/dev/null || echo active)
        nv=$(avail ".$1[\"$n\"]")
        out=$(jq -c --arg n "$n" --arg v "$v" --arg s "$s" --arg nv "$nv" '. + [{name: $n, status: $s, version: $v, update: (if $nv != "" and $nv != $v then "available" else "none" end), update_version: (if $nv != "" and $nv != $v then $nv else "" end)}]' <<< "$out")
    done
    echo "$out"
}
update_items() {   # plugins|themes <name>…
    local kind="$1" n nv; shift
    for n in "$@"; do
        nv=$(avail ".${kind}[\"$n\"]"); [[ -n "$nv" && -d "${core}/wp-content/${kind}/${n}" ]] || { echo "Warning: ${n} could not be found." >&2; continue; }
        echo "$nv" > "${core}/wp-content/${kind}/${n}/version.txt"; echo "<?php // added in ${nv}" > "${core}/wp-content/${kind}/${n}/new-in-${nv}.php"
        echo "-- migrated by ${n} ${nv}" >> "${stub}/db.sql"
        [[ -f "${stub}/break" ]] && echo "boom" > "${core}/wp-content/${kind}/${n}/FATAL"
        echo "Success: Updated ${n} to ${nv}."
    done
    [[ -f "${stub}/cli-fails" ]] && { echo "Error: Could not copy file." >&2; return 1; }
    return 0
}
case "${1:-} ${2:-}" in
    "core version") cat "${core}/wp-includes/version.txt" ;;
    "core check-update")
        nv=$(avail .core); cur=$(cat "${core}/wp-includes/version.txt")
        if [[ -n "$nv" && "$nv" != "$cur" ]]; then jq -n --arg v "$nv" '[{version: $v, update_type: "minor", package_url: "https://example.test/wp.zip"}]'; else echo '[]'; fi ;;
    "core update") nv=$(avail .core); echo "$nv" > "${core}/wp-includes/version.txt"; echo "<?php // $nv" > "${core}/wp-admin/new-in-${nv}.php"; echo "-- core ${nv}" >> "${stub}/db.sql"; echo "Success: WordPress updated successfully." ;;
    "core update-db") echo "Success: WordPress database already at latest db version 57155." ;;
    "plugin list") list plugins ;;
    "theme list")  list themes ;;
    "plugin update") shift 2; update_items plugins "$@" ;;
    "theme update")  shift 2; update_items themes "$@" ;;
    "db export") [[ -f "${stub}/db-fails" ]] && { echo "Error: mysqldump failed" >&2; exit 1; }; cat "${stub}/db.sql" ;;
    "db import") cat > "${stub}/db.sql" ;;
    "cache flush") echo "Success: The cache was flushed." ;;
    "option get") case "${3:-}" in siteurl|home) echo "https://site.test" ;; esac ;;
    "user list") echo "anna" ;;
    "user get") case "${3:-}" in anna|boss) echo "administrator" ;; writer) echo "author" ;; *) echo "Error: Invalid user ID, email or login" >&2; exit 1 ;; esac ;;
    "transient set") printf '%s %s %s\n' "$3" "$4" "${5:-}" >> "${stub}/transients"; echo "Success: Transient added." ;;
    "eval "*)
        case "$2" in
            *WP_CONTENT_DIR*) echo "${core}/wp-content" ;;
            *) if find "${core}/wp-content" -name FATAL 2>/dev/null | grep -q .; then echo "PHP Fatal error: Uncaught Error in plugin" >&2; exit 255; fi; echo "cipi-ok" ;;
        esac ;;
    *) echo "Error: unknown command: $*" >&2; exit 1 ;;
esac
