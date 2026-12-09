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
# Nothing restarts and nothing is deployed.
#############################################
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 5.28.1 — the folder of the cipi.yml crontab lines, the SQLite guard of the recipes..."

# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh"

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
