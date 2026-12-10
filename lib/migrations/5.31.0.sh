#!/bin/bash
#############################################
# Cipi Migration 5.31.0
#
# Install the Python helpers of `cipi serverless` (lib/serverless.sh):
# cipi-serverless.py (the environment plan, the package, CloudFront's
# configuration, eject) and cipi-lambda-proxy.py (the proxy of Lambda routes,
# and the event and check of a deploy). self-update never re-execs, so the
# copy loop running right now is the pre-5.31.0 one: it copies lib/*.sh into
# /opt/cipi/lib, and a Python file never lands there. Without this step every
# `cipi serverless` command on an upgraded server fails at its first helper.
#
# Nothing is turned on: Lambda stays off until `cipi serverless setup` or
# `cipi serverless enable`, after `cipi aws install`.
#############################################

# Every step tolerates failure and carries on. A migration that aborts makes
# self-update refuse the whole release and pins the server on the old version,
# retrying and failing every night.
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"

GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'; NC=$'\033[0m'

echo "Migration 5.31.0 — the helpers of cipi serverless..."

install_serverless_helpers() {
    local src="" here name installed=0
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd || true)"
    # The release being installed carries the .py; /opt/cipi/lib may not yet.
    if [[ -n "${CIPI_UPDATE_TMP:-}" && -f "${CIPI_UPDATE_TMP}/lib/cipi-serverless.py" ]]; then
        src="${CIPI_UPDATE_TMP}/lib"
    elif [[ -n "$here" && -f "${here}/cipi-serverless.py" ]]; then
        src="$here"
    elif [[ -f "${CIPI_LIB}/cipi-serverless.py" ]]; then
        src="$CIPI_LIB"
    else
        echo -e "  ${YELLOW}⚠${NC} no source tree for the cipi serverless helpers — run: cipi self-update"
        return 0
    fi
    [[ -d "$CIPI_LIB" ]] || return 0
    for name in cipi-serverless.py cipi-lambda-proxy.py; do
        [[ -f "${src}/${name}" ]] || continue
        [[ "${src}/${name}" -ef "${CIPI_LIB}/${name}" ]] && { installed=$((installed + 1)); continue; }
        if install -m 600 -o root -g root "${src}/${name}" "${CIPI_LIB}/${name}" 2>/dev/null; then
            installed=$((installed + 1))
        else
            echo -e "  ${YELLOW}⚠${NC} could not install ${CIPI_LIB}/${name}"
        fi
    done
    [[ "$installed" -gt 0 ]] && echo -e "  ${GREEN}✓${NC} cipi serverless helpers in ${CIPI_LIB}"
    return 0
}

install_serverless_helpers || echo -e "  ${YELLOW}⚠${NC} helper install step skipped"

echo "Migration 5.31.0 complete"
exit 0
