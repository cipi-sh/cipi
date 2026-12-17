#!/bin/bash
#############################################
# Cipi Migration 5.34.0
#
#  The PHP security release of 2026-12-17: 8.2.37, 8.3.38, 8.4.29, 8.5.14
#  and 8.6.1 (php_security_floor in common.sh), announced the day before with
#  CRITICAL as its highest severity. Runs `cipi php upgrade` now instead of
#  at the next 03:30 run: the packages are upgraded from the repository and
#  every PHP-FPM that changed is restarted.
#
#  A repository that does not have them yet (packages.sury.org is usually
#  first, the Launchpad PPA and the Ubuntu archive follow) changes nothing
#  here: the nightly run installs them when they are there, and until then
#  `cipi php list` and `cipi pending` call the version vulnerable.
#
#  Not reached by apt: an Octane app runs the PHP inside its FrankenPHP
#  binary — `cipi php upgrade` lists each one below the patched release.
#
#  Nothing else in 5.34.0 needs a migration: the sudoers whitelist of the
#  panel (`cipi db uninstall`) is written again by every self-update.
#############################################

# Tolerates failure and carries on. A migration that aborts makes self-update
# refuse the whole release and pins the server on the old version, retrying
# and failing every night.
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 5.34.0 — the PHP security release of 2026-12-17 (8.2.37, 8.3.38, 8.4.29, 8.5.14, 8.6.1)..."

php_security_release() (
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/common.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/common.sh could not be read — run: cipi php upgrade"; exit 0; }
    [[ -f "${CIPI_LIB}/php.sh" ]] || { echo "  WARNING: ${CIPI_LIB}/php.sh is missing — run: cipi php upgrade"; exit 0; }
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/php.sh" 2>/dev/null || { echo "  WARNING: ${CIPI_LIB}/php.sh could not be read — run: cipi php upgrade"; exit 0; }
    echo "  Running cipi php upgrade now..."
    _php_upgrade || echo "  WARNING: a PHP version is below the patched release, or the upgrade failed — run: cipi php upgrade"
)
php_security_release || echo "  WARNING: the PHP upgrade did not complete — run: cipi php upgrade"

echo "Migration 5.34.0 complete"
