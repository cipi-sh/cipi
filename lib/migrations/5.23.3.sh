#!/bin/bash
#############################################
# Cipi Migration 5.23.3
#
#  Laravel Rust apps. The driver of an app's database is compiled into its
#  binary — a Cargo feature of laravel-rust — and Laravel's skeleton enables
#  PostgreSQL's alone. On a server whose databases are MariaDB, a deploy of
#  that skeleton stopped before the build (5.23.1):
#
#      The database of this app is MariaDB (DATABASE_URL in ~/shared/.env) and
#      the binary of this repository would have no driver for it
#
#  and the way on was a commit to a repository that is often Laravel's own.
#  The recipe now gives the build the driver it lacks (cargo build --features
#  laravel-rust/database-mysql — what naming it in Cargo.toml does; the
#  repository and its Cargo.lock are not changed), and stops only where cargo
#  cannot add it. deploy.php of every Laravel Rust app gets those lines:
#  rust:driver and rust:build, defined again (deployer_rust_driver_ensure_hook).
#
#  A deploy.php that was edited by hand is left as it is and named. Nothing
#  restarts, nothing is deployed: the next deploy of each app is the first one
#  that builds with its driver. Apps of every other type are not touched.
#############################################
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 5.23.3 — Laravel Rust: the build gets the database driver it lacks..."

# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh"

if [[ ! -f "${CIPI_CONFIG}/apps.json" ]]; then
    echo "  no apps"
    echo "Migration 5.23.3 complete"
    exit 0
fi
if ! declare -f deployer_rust_driver_ensure_hook >/dev/null 2>&1; then
    echo "  WARNING: common.sh has no deployer_rust_driver_ensure_hook — nothing changed"
    echo "Migration 5.23.3 complete"
    exit 0
fi

n=0; seen=0
while IFS= read -r u; do
    [[ "$u" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
    id "$u" &>/dev/null || continue
    df="/home/${u}/.deployer/deploy.php"
    [[ -f "$df" ]] || continue
    seen=$((seen + 1))
    before_sum=$(app_read "$u" "$df" 2>/dev/null | md5sum || true)
    rc=0
    deployer_rust_driver_ensure_hook "$u" || rc=$?
    again=$(deployer_recipe_again_cmd "$u")
    case "$rc" in
        0)
            [[ "$(app_read "$u" "$df" 2>/dev/null | md5sum || true)" != "$before_sum" ]] && n=$((n + 1))
            ;;
        2)
            echo "  ${u}: deploy.php was edited by hand — left as it is: a database without its driver in Cargo.toml still"
            echo "        stops its deploy (or, on a recipe without the check, fails after the build). To have the driver"
            echo "        added to the build, let Cipi write the recipe again (your edits are lost): ${again}"
            ;;
        *)
            echo "  WARNING: ${u}: deploy.php not updated (written again by: ${again})"
            ;;
    esac
done < <(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select(.value.node_framework == "laravel-rust") | .key' 2>/dev/null || true)

if (( n > 0 )); then
    echo "  deploy.php: ${n} Laravel Rust app(s) build with the driver of their database, in Cargo.toml or not"
    log_action "RUST DRIVER ADDED TO THE BUILD: ${n} deploy.php updated" 2>/dev/null || true
elif (( seen > 0 )); then
    echo "  deploy.php: nothing to change"
else
    echo "  no Laravel Rust apps"
fi
echo "Migration 5.23.3 complete"
exit 0
