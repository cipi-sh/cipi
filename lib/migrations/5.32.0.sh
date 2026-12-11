#!/bin/bash
#############################################
# Cipi Migration 5.32.0
#
# `cipi autoupdate` now also patches CrowdSec, cloudflared, Tailscale and
# NetBird, from their vendors' repositories, while each is in use (issue
# #628). A component nobody decided about is on, as the others are — except
# on a server where automatic updates were switched off for every component:
# there the four start off too, since the operator patches by hand.
#
# The nightly job is the same command; its file is written again only for
# its comment, which names the new components.
#
# Nothing changes for CrowdSec's rescue listener (issue #627): it stays as it
# is until `cipi crowdsec rescue off` or `enable --no-rescue`.
#############################################

# Every step tolerates failure and carries on. A migration that aborts makes
# self-update refuse the whole release and pins the server on the old version,
# retrying and failing every night.
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"

GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'; NC=$'\033[0m'

echo "Migration 5.32.0 — CrowdSec, cloudflared, Tailscale and NetBird in the nightly updates..."

autoupdate_new_components() {
    [[ -f "${CIPI_LIB}/common.sh" && -f "${CIPI_LIB}/autoupdate.sh" ]] || return 0
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" || return 0
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/autoupdate.sh" || return 0
    local j c all_off=true
    j=$(vault_read autoupdate.json 2>/dev/null) || j='{}'
    for c in composer node frankenphp nginx valkey pgsql mariadb; do
        # (not `.[$c] // …`: jq's // takes false for missing)
        [[ "$(jq -r --arg c "$c" 'if type == "object" and has($c) then .[$c] | tostring else "unset" end' <<< "$j" 2>/dev/null)" == "false" ]] || { all_off=false; break; }
    done
    if [[ "$all_off" == true ]]; then
        for c in crowdsec cloudflared tailscale netbird; do
            [[ "$(jq -r --arg c "$c" 'if type == "object" and has($c) then .[$c] | tostring else "unset" end' <<< "$j" 2>/dev/null)" == "unset" ]] || continue
            _autoupdate_set "$c" false >/dev/null 2>&1 || true
        done
        echo -e "  ${GREEN}✓${NC} automatic updates are off on this server: CrowdSec, cloudflared, Tailscale and NetBird stay off too (cipi autoupdate on <name>)"
    else
        echo -e "  ${GREEN}✓${NC} CrowdSec, cloudflared, Tailscale and NetBird are patched every night while in use (cipi autoupdate off <name>)"
    fi
    if [[ -f "$AUTOUPDATE_CRON" ]]; then
        autoupdate_cron_write 2>/dev/null || echo -e "  ${YELLOW}⚠${NC} could not rewrite ${AUTOUPDATE_CRON} (its job is unchanged)"
    fi
    return 0
}

( autoupdate_new_components ) || echo -e "  ${YELLOW}⚠${NC} autoupdate step skipped"

echo "Migration 5.32.0 complete"
exit 0
