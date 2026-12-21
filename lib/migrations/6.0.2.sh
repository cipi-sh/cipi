#!/bin/bash
#############################################
# Cipi Migration 6.0.2
#
#  /etc/cipi/version readable by the panel's API (#651).
#  The API reads that file to know what this server can do: the balancers,
#  the scanner and the other Cipi 6 sections are refused on a core it does
#  not know. setup.sh and every self-update wrote it with the umask they ran
#  under: on a server set up with a stricter one than 022 it was root's
#  alone, and every such section answered 503 ("an unknown Cipi version") on
#  a server that runs the very version asked for. The file is not a secret
#  — `cipi version` prints it — and /etc/cipi itself stays root:cipi-api 750:
#  644 here, as setup.sh and self-update write it from now on.
#  Run again, it changes nothing.
#
#  The scanner's engines (cipi secscan tools install, cipi secscan <app> on
#  --engines=…) are installed with the command's own yes from 6.0.2 on: no
#  migration — the panel's Install installs them.
#############################################

# Tolerates failure and carries on. A migration that aborts makes self-update
# refuse the whole release and pins the server on the old version.
set -uo pipefail

export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"

echo "Migration 6.0.2 — the version of Cipi, readable by the panel's API..."

f="${CIPI_CONFIG}/version"
if [[ -L "$f" ]]; then
    echo "  ${f} is a link — not followed, left as it is"
elif [[ -f "$f" ]]; then
    mode=$(stat -c '%a' "$f" 2>/dev/null || echo "")
    if [[ "$mode" == 644 ]]; then
        echo "  ${f} is readable already"
    elif chmod 644 "$f" 2>/dev/null; then
        echo "  ${f}: ${mode:-?} → 644 — the API reads which Cipi this is"
    else
        echo "  WARNING: ${f} could not be made readable (${mode:-?}): the panel may answer 'an unknown Cipi version' — chmod 644 ${f}"
    fi
fi

echo "Migration 6.0.2 complete"
exit 0
