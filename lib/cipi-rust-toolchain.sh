#!/bin/bash
#############################################
# Cipi — the Rust toolchain a Laravel Rust app asks for (root)
#
# A server has one stable Rust (cipi rust, /opt/cipi/rust). An app whose
# repository pins another one — `channel = "1.99.0"` in rust-toolchain.toml —
# is built with that one: the deploy recipe reads the channel, as the app,
# and calls this script through sudo. It installs the toolchain when it is
# not there (rustup, minimal profile: rustc, cargo, the standard library) and
# prints the directory of its cargo and rustc, which the recipe puts first on
# the PATH of the build.
#
# What it trusts from the caller: nothing but the channel's shape. No file of
# the app is read here — the recipe reads it and passes one word — and the
# word must be a release channel, a version, or a dated nightly or beta.
# `components`, `targets`, `profile` and `path` in the file are not passed
# and not used.
#
# A toolchain is some hundreds of megabytes: at most RUST_TOOLCHAINS_MAX of
# them beside stable (cipi rust prune removes the ones no app names).
#
# Usage: cipi-rust-toolchain <app> <channel>
#############################################
set -uo pipefail
umask 022
export LC_ALL=C

APP="${1:-}"; CHANNEL="${2:-}"
die() { echo "cipi-rust-toolchain: $*" >&2; exit "${2:-1}"; }

[[ "$APP" =~ ^[a-z][a-z0-9]{2,31}$ ]] || { echo "cipi-rust-toolchain: invalid app name" >&2; exit 2; }
[[ "$(id -u)" -eq 0 ]] || { echo "cipi-rust-toolchain: must run as root" >&2; exit 2; }
if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" && "$SUDO_USER" != "$APP" ]]; then
    echo "cipi-rust-toolchain: ${SUDO_USER} cannot ask for ${APP}" >&2; exit 2
fi
[[ $# -eq 2 ]] || { echo "Usage: cipi-rust-toolchain <app> <channel>" >&2; exit 2; }

# stable | beta | nightly | 1.99 | 1.99.0 | nightly-2026-11-30 | beta-2026-11-30
[[ "$CHANNEL" =~ ^(stable|beta|nightly|[0-9]{1,2}\.[0-9]{1,3}(\.[0-9]{1,3})?|(nightly|beta)-20[0-9]{2}-[01][0-9]-[0-3][0-9])$ ]] \
    || { echo "cipi-rust-toolchain: '${CHANNEL}' is not a channel Cipi installs (stable, beta, nightly, a version such as 1.99.0, nightly-YYYY-MM-DD)" >&2; exit 2; }

STATE="${CIPI_NODE_STATE_DIR:-/var/lib/cipi/node}/${APP}.json"
[[ -f "$STATE" && "$(jq -r '.framework // ""' "$STATE" 2>/dev/null)" == "laravel-rust" ]] \
    || { echo "cipi-rust-toolchain: ${APP} is not a Laravel Rust app" >&2; exit 2; }

ROOT="${CIPI_RUST_ROOT:-/opt/cipi/rust}"
MARKS="${CIPI_RUST_STATE_DIR:-/var/lib/cipi/rust}"
MAX="${CIPI_RUST_TOOLCHAINS_MAX:-6}"
RUSTUP="${ROOT}/cargo/bin/rustup"
[[ -x "$RUSTUP" && -x "${ROOT}/bin/cargo" ]] || die "Rust is not installed on this server (cipi rust install)"

mark() {   # what `cipi rust status` and `cipi rust prune` read
    install -d -m 700 -o root -g root "$MARKS" 2>/dev/null || return 0
    printf '%s\n' "$1" > "${MARKS}/${APP}.toolchain" 2>/dev/null || true
}

# The server's own toolchain: nothing to install.
if [[ "$CHANNEL" == "stable" ]]; then
    mark stable
    readlink -f "${ROOT}/bin"
    exit 0
fi

case "$(uname -m)" in
    x86_64)        TRIPLE="x86_64-unknown-linux-gnu" ;;
    aarch64|arm64) TRIPLE="aarch64-unknown-linux-gnu" ;;
    *) die "unsupported CPU architecture: $(uname -m)" ;;
esac
DIR="${ROOT}/rustup/toolchains/${CHANNEL}-${TRIPLE}"

exec 9>"/run/lock/cipi-rust-toolchain.lock"
flock -w 1800 9 || die "another toolchain is still being installed"

if [[ ! -x "${DIR}/bin/cargo" || ! -x "${DIR}/bin/rustc" ]]; then
    others=0
    for d in "${ROOT}/rustup/toolchains"/*-"${TRIPLE}"; do
        [[ -d "$d" ]] || continue
        [[ "$(basename "$d")" == "stable-${TRIPLE}" ]] && continue
        others=$((others + 1))
    done
    if (( others >= MAX )); then
        die "${others} toolchains are installed beside stable, the most Cipi keeps — as root: cipi rust prune"
    fi
    echo "[cipi-rust] installing Rust ${CHANNEL} (rust-toolchain.toml of ${APP})" >&2
    if ! timeout 1500 env RUSTUP_HOME="${ROOT}/rustup" CARGO_HOME="${ROOT}/cargo" \
            "$RUSTUP" toolchain install "$CHANNEL" --profile minimal --no-self-update >/dev/null 2>"/run/cipi-rust-toolchain.err"; then
        tail -n 5 /run/cipi-rust-toolchain.err >&2 2>/dev/null || true
        rm -f /run/cipi-rust-toolchain.err
        die "rustup could not install Rust ${CHANNEL}"
    fi
    rm -f /run/cipi-rust-toolchain.err
    [[ -x "${DIR}/bin/cargo" && -x "${DIR}/bin/rustc" ]] || die "Rust ${CHANNEL} was installed but ${DIR}/bin has no cargo"
    # Read and run by every app user; written by root only.
    chown -R root:root "${ROOT}/rustup/toolchains" 2>/dev/null || true
    chmod -R u+rwX,go+rX,go-w "${ROOT}/rustup/toolchains" 2>/dev/null || true
    logger -t cipi "RUST TOOLCHAIN INSTALLED: ${CHANNEL} for ${APP}" 2>/dev/null || true
fi

mark "$CHANNEL"
printf '%s\n' "${DIR}/bin"
exit 0
