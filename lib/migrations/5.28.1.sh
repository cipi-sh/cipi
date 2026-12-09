#!/bin/bash
#############################################
# Cipi Migration 5.28.1
#
#  Crontabs (#611). The lines of cipi.yml `crons:` that `cipi yml apply`
#  wrote — by hand, or after a push with `cipi yml auto` on — had no folder:
#  `<schedule> cd  && env … artisan …  # cipi-yml`. Cron ran them from the
#  app's home, where the release is not. Each such line gets the folder the
#  apply gives it now: ~/current, ~/htdocs for a custom app. Nothing else in
#  a crontab changes: lines Cipi wrote for cipi.yml end with `# cipi-yml`,
#  and only those that have `cd  && ` are touched.
#
#  The SQLite guard of the recipes. cipi:data_guard (5.26.0) read
#  DB_CONNECTION and DB_DATABASE for every type: a Laravel Rust or Laravel Go
#  app with a DB_CONNECTION=sqlite in its .env — its database in DATABASE_URL,
#  where Cipi keeps it — was stopped on Laravel's database/database.sqlite.
#  The hook of each recipe that has it (lib/deployer/shared.php, appended
#  once) is written again, from its first line to its last; the rest of
#  deploy.php is left as it is. A hook edited by hand is left alone, and said.
#
#  The daily drop of the RAM cache (#615). Root's crontab ran at 05:50
#  `echo 3 > /proc/sys/vm/drop_caches` and, when it fitted in RAM,
#  `swapoff -a && swapon -a`: every morning nginx, PHP-FPM, MariaDB and Valkey
#  read their files from disk again. The line setup.sh wrote — 5.9.0's, with
#  the memory check, or the one before it — goes, with its comment; every
#  other line of the crontab stays, a drop_caches line of someone's own too.
#
# Nothing restarts and nothing is deployed.
#############################################
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 5.28.1 — the folder of the cipi.yml crontab lines, the SQLite guard of the recipes, no daily drop of the RAM cache..."

# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh"

# ── no daily drop of the RAM cache (#615) ────────────────────
# Root's, on a server with apps or without. The lines setup.sh wrote, word
# for word: the one of 5.9.0 (memory check) and the one before it, which a
# server keeps if 5.9.0 could not rewrite it; and their comment, of one line
# (before 5.9.0) or three.
IFS= read -r drop_59 <<'CRON' || true
50 5 * * * echo 3 > /proc/sys/vm/drop_caches && awk '/^MemAvailable:/{a=$2} /^SwapTotal:/{t=$2} /^SwapFree:/{f=$2} END{exit !(t>f && a>(t-f)*2)}' /proc/meminfo && swapoff -a && swapon -a 2>/dev/null
CRON
drop_old='50 5 * * * echo 3 > /proc/sys/vm/drop_caches && swapoff -a && swapon -a 2>/dev/null'
drop_lines=(
    "$drop_59" "$drop_old"
    '# Clear RAM cache (daily 5:50 AM)'
    '# Clear RAM cache (daily 5:50 AM). Swap is emptied only when what is in it fits'
    '# in the available RAM with room to spare — on a small server whose swap is in'
    '# real use, swapoff pushed everything back at once and the OOM killer chose.'
)
cron_now=$(crontab -l 2>/dev/null || true)
if grep -qxF -e "$drop_59" -e "$drop_old" <<< "$cron_now"; then
    drop_pat=$(printf '%s\n' "${drop_lines[@]}")
    cron_new=$(grep -vxF -- "$drop_pat" <<< "$cron_now" || true)
    gone=$(grep -cxF -- "$drop_pat" <<< "$cron_now" || true)
    # Those lines alone, the others as they were: the crontab comes out shorter by them, not more.
    if [[ -n "$cron_new" && "$(wc -l <<< "$cron_new")" == "$(( $(wc -l <<< "$cron_now") - gone ))" ]] \
       && crontab - <<< "$cron_new" 2>/dev/null; then
        echo "  cron: no daily drop of the RAM cache and flush of the swap at 05:50"
    else
        echo "  WARNING: could not rewrite root's crontab — the 05:50 drop_caches line is still there (sudo crontab -e to take it out)"
    fi
    cron_now=$(crontab -l 2>/dev/null || true)
fi
if grep -qF 'drop_caches' <<< "$cron_now" && ! grep -qxF -e "$drop_59" -e "$drop_old" <<< "$cron_now"; then
    echo "  NOTE: root's crontab has a drop_caches line that is not the one Cipi wrote — left as it is"
fi

if [[ ! -f "${CIPI_CONFIG}/apps.json" ]]; then
    echo "  no apps"
    echo "Migration 5.28.1 complete"
    exit 0
fi
# shellcheck source=/dev/null
source "${CIPI_LIB}/yml.sh"

apps_json=$(vault_read apps.json 2>/dev/null || echo '{}')

n=0
while IFS= read -r a; do
    [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
    id "$a" &>/dev/null || continue
    cur=$(crontab -u "$a" -l 2>/dev/null || true)
    grep -qE '^[^#].* cd  && .*# cipi-yml$' <<< "$cur" || continue
    wd=$(_yml_post_deploy_workdir "$a")
    # Quoted, so `&` in the replacement is not the matched text (bash 5.2).
    rep=" cd ${wd} && "
    new=$(while IFS= read -r line; do
        if [[ "$line" =~ ^[^#].*\ cd\ \ \&\&\ .*#\ cipi-yml$ ]]; then
            printf '%s\n' "${line/" cd  && "/"$rep"}"
        else
            printf '%s\n' "$line"
        fi
    done <<< "$cur")
    if printf '%s\n' "$new" | crontab -u "$a" -; then
        n=$((n + 1))
    else
        echo "  WARNING: ${a}: crontab kept as it was — cipi yml apply ${a} writes its lines again"
    fi
done < <(jq -r 'keys[]' <<< "$apps_json" 2>/dev/null || true)
(( n > 0 )) && echo "  crontab: the cipi.yml lines of ${n} app(s) run in the live release"

# ── the SQLite guard of the recipes ──────────────────────────
n=0
while IFS= read -r a; do
    [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
    id "$a" &>/dev/null || continue
    df="/home/${a}/.deployer/deploy.php"
    [[ -f "$df" ]] || continue
    grep -q 'cipi:shared-dirs' "$df" 2>/dev/null || continue
    before=$(cksum < "$df")
    rc=0
    deployer_shared_ensure_hook "$a" || rc=$?
    case "$rc" in
        0) [[ "$(cksum < "$df")" != "$before" ]] && n=$((n + 1)) ;;
        1) echo "  ${a}: deploy.php not updated (edited by hand?) — written again by: $(deployer_recipe_again_cmd "$a" 2>/dev/null || echo "cipi app deploy-config ${a} --regenerate")" ;;
    esac
done < <(jq -r 'keys[]' <<< "$apps_json" 2>/dev/null || true)
(( n > 0 )) && echo "  deploy.php: the SQLite guard of ${n} app(s) reads DB_CONNECTION and DB_DATABASE for Laravel alone"

echo "Migration 5.28.1 complete"
