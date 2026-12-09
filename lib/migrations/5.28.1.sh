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
# Nothing restarts and nothing is deployed.
#############################################
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 5.28.1 — the folder of the cipi.yml crontab lines..."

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

echo "Migration 5.28.1 complete"
