#!/bin/bash
#############################################
# Cipi — Security Scanner: run a network engine pinned to this server
#
#   cipi-secscan-net.sh <hosts file> <user> -- <command> [args…]
#
# The engines Cipi packages (Nuclei, WPScan, Nikto, ZAP) take a URL and
# resolve its name themselves. Here they run in a mount namespace of their
# own, where /etc/hosts is the file given: in it the app's domains are
# 127.0.0.1. So what they scan is the app on this server — not whatever the
# public DNS says the name is today — and as an unprivileged user.
# Nothing outside the namespace sees that hosts file.
#############################################
set -u
hosts="${1:-}"; user="${2:-}"
[[ "${3:-}" == "--" && -f "$hosts" && -n "$user" && $# -gt 3 ]] || { echo "usage: cipi-secscan-net.sh <hosts file> <user> -- <command>…" >&2; exit 64; }
shift 3
command -v unshare >/dev/null 2>&1 || { echo "unshare is not installed (util-linux)" >&2; exit 69; }
exec unshare -m -- /bin/sh -c 'mount --bind "$0" /etc/hosts || { echo "the hosts file could not be put in place" >&2; exit 97; }; u="$1"; shift; exec runuser -u "$u" -- "$@"' "$hosts" "$user" "$@"
