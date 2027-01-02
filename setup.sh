#!/bin/bash

#############################################
# Cipi Installer
# Version: see version.md
# Author: Andrea Pollastri
# License: MIT
#############################################

set -e
set -o pipefail

REPO="cipi-sh/cipi"
BRANCH="${1:-latest}"
BUILD=""  # resolved from version.md after git clone in install_cipi()

CIPI_LIB="/opt/cipi/lib"
CIPI_CONFIG="/etc/cipi"
CIPI_LOG="/var/log/cipi"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
DIM='\033[2m'
NC='\033[0m'
BOLD='\033[1m'

export DEBIAN_FRONTEND=noninteractive

APT_OPTS='-o DPkg::Lock::Timeout=300'

_cipi_apt_notice_if_locked() {
    if fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1; then
        echo -e "${YELLOW}System updates in progress, waiting for apt to be available...${NC}"
    fi
}

_cipi_apt_configure_lock_timeout() {
    cat > /etc/apt/apt.conf.d/00cipi-lock-timeout <<'EOF'
DPkg::Lock::Timeout "300";
EOF
}

_cipi_apt_update() {
    _cipi_apt_notice_if_locked
    apt-get $APT_OPTS update "$@"
}

_cipi_apt_install() {
    _cipi_apt_notice_if_locked
    apt-get $APT_OPTS install "$@"
}

show_logo() {
    clear
    echo -e "${GREEN}${BOLD}"
    echo " ██████ ██ ██████  ██"
    echo "██      ██ ██   ██ ██"
    echo "██      ██ ██████  ██"
    echo "██      ██ ██      ██"
    echo " ██████ ██ ██      ██"
    echo ""
    echo " v${BUILD} — Installation"
    echo -e "${NC}"
    sleep 2
}

step_msg() {
    clear
    echo -e "\n${GREEN}${BOLD}$1${NC}\n"
    sleep 1
}

# ── CHECKS ────────────────────────────────────────────────────

# ubuntu or debian, set by check_requirements. The same names as in
# lib/distro.sh, which is not on the server yet and lib/php-apt.sh needs.
CIPI_OS=ubuntu
cipi_os_id() { echo "$CIPI_OS"; }
cipi_os_name() { if [ "$CIPI_OS" = debian ]; then echo Debian; else echo Ubuntu; fi; }

# Prints the kind of shared-kernel environment this is (docker, lxc, openvz,
# wsl, …) and nothing on bare metal or a full VM (KVM, VMware, Hyper-V, Xen).
# systemd-detect-virt knows best, but a container image often ships without
# systemd: the files and kernel names below cover those.
detect_container() {
    local v=""
    if command -v systemd-detect-virt >/dev/null 2>&1; then
        v=$(systemd-detect-virt --container 2>/dev/null || true)
        if [ "$v" = "none" ]; then v=""; fi
    fi
    if [ -z "$v" ]; then
        if [ -f /.dockerenv ]; then
            v="docker"
        elif [ -f /run/.containerenv ]; then
            v="podman"
        elif grep -qi 'microsoft' /proc/sys/kernel/osrelease 2>/dev/null; then
            v="wsl"
        elif grep -qi 'orbstack' /proc/sys/kernel/osrelease 2>/dev/null; then
            v="orbstack"
        elif [ -d /proc/vz ] && [ ! -d /proc/bc ]; then
            v="openvz"
        elif [ -r /proc/1/environ ]; then
            v=$(tr '\0' '\n' < /proc/1/environ 2>/dev/null | sed -n 's/^container=//p' | head -1 || true)
        fi
    fi
    echo "$v"
}

check_requirements() {
    step_msg "Checking requirements..."

    if [ "$(id -u)" != "0" ]; then
        echo -e "${RED}Error: run as root (sudo)${NC}"
        exit 1
    fi

    # Before the OS check: no Ubuntu release makes a container a server.
    local virt virt_name
    virt=$(detect_container)
    if [ -n "$virt" ]; then
        case "$virt" in
            openvz)             virt_name="an OpenVZ / Virtuozzo container" ;;
            lxc|lxc-libvirt)    virt_name="an LXC container (LXD, Incus, Proxmox CT)" ;;
            docker)             virt_name="a Docker container" ;;
            podman)             virt_name="a Podman container" ;;
            wsl)                virt_name="WSL (Windows Subsystem for Linux)" ;;
            orbstack)           virt_name="an OrbStack machine" ;;
            systemd-nspawn)     virt_name="a systemd-nspawn container" ;;
            *)                  virt_name="a container (${virt})" ;;
        esac
        echo -e "${RED}Error: Cipi cannot be installed here: this is ${virt_name}, not a full server.${NC}"
        echo ""
        echo "Cipi needs a kernel of its own. It sets up the firewall (UFW), fail2ban, swap,"
        echo "kernel parameters and systemd services, and an environment that shares the"
        echo "host's kernel does not allow that."
        echo ""
        echo "Not supported: shared-kernel virtualization (OpenVZ, LXC) and container"
        echo "runtimes, including the desktop ones that emulate a Linux machine (Docker"
        echo "Desktop, Podman, OrbStack, WSL)."
        echo ""
        echo -e "Use a VPS or VM with full virtualization (${BOLD}KVM, VMware, Hyper-V, Xen HVM${NC})"
        echo "or a bare-metal server, with Ubuntu 24.04 LTS or 26.04 LTS, or Debian 13."
        exit 1
    fi

    if [ ! -f /etc/os-release ]; then
        echo -e "${RED}Error: cannot detect OS${NC}"
        exit 1
    fi

    . /etc/os-release

    case "$ID" in
        ubuntu) CIPI_OS=ubuntu ;;
        debian) CIPI_OS=debian ;;
        *)
            echo -e "${RED}Error: Cipi requires Ubuntu or Debian (found: $ID)${NC}"
            exit 1
            ;;
    esac

    # The releases Cipi is built and tested on: a new one is added here once
    # it is tested. The repositories the installer uses do not cover the interim
    # releases of Ubuntu (in December 2026: no PHP 8.5 or 8.6 for 25.04 and
    # 25.10, no nginx.org for 26.10), and an install that stops halfway leaves
    # the server half set up. Of Debian, 13 (#668): 12 has no Valkey but in its
    # backports, a release without the security fixes, and sury.org and
    # nginx.org have nothing for 14 yet.
    case "${CIPI_OS} ${VERSION_ID:-}" in
        "ubuntu 24.04"|"ubuntu 26.04"|"debian 13") ;;
        debian*)
            # No VERSION_ID: testing and unstable say none.
            echo -e "${RED}Error: of Debian, Cipi requires 13 (found: ${VERSION_ID:-${VERSION_CODENAME:-unknown}})${NC}"
            echo ""
            echo "It is the release of Debian that Cipi is built and tested on."
            echo "Nothing was changed on this server. Use a fresh one with Debian 13 or Ubuntu 26.04 LTS."
            exit 1
            ;;
        *)
            echo -e "${RED}Error: Cipi requires Ubuntu 24.04 LTS or 26.04 LTS (found: ${VERSION_ID:-unknown})${NC}"
            echo ""
            echo "Cipi is built and tested on those two releases only."
            echo "Nothing was changed on this server. Use a fresh one with Ubuntu 26.04 LTS."
            exit 1
            ;;
    esac

    echo -e "${GREEN}✓ $(cipi_os_name) $VERSION_ID — root${NC}"
}

# ── APT HELPERS (bootstrap lib/php-apt.sh before /opt/cipi exists) ──

_cipi_source_apt_helpers() {
    if [[ -f "${CIPI_LIB}/php-apt.sh" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/php-apt.sh"
        return 0
    fi
    local dest="/tmp/cipi-php-apt-$$.sh"
    local url="https://raw.githubusercontent.com/${REPO}/refs/heads/${BRANCH}/lib/php-apt.sh"
    if curl -fsSL "$url" -o "$dest" 2>/dev/null; then
        # shellcheck source=/dev/null
        source "$dest"
        rm -f "$dest"
        return 0
    fi
    rm -f "$dest"
    return 1
}

_cipi_sanitize_known_broken_apt_sources() {
    local cn
    cn="$(lsb_release -cs 2>/dev/null || true)"
    case "$cn" in
        resolute|questing)
            rm -f /etc/apt/sources.list.d/mariadb.list
            rm -f /etc/apt/sources.list.d/ondrej-ubuntu-php*.list \
                  /etc/apt/sources.list.d/ondrej-ubuntu-php*.sources 2>/dev/null || true
            ;;
    esac
}

# ── BASE PACKAGES ─────────────────────────────────────────────

install_basics() {
    step_msg "Installing base packages..."

    _cipi_sanitize_known_broken_apt_sources
    _cipi_apt_configure_lock_timeout
    _cipi_apt_update -qq
    # add-apt-repository is for Ubuntu's PPAs: Debian has no such package. A
    # small Debian comes without sudo, rsyslog (auth.log, the firewall's log and
    # Cipi's audit trail) or the tools below, which Ubuntu always has.
    local os_pkgs="software-properties-common"
    if [ "$CIPI_OS" = debian ]; then
        os_pkgs="sudo rsyslog python3 psmisc procps iproute2 iptables"
        # Debian's cron recommends a mail server, and apt would install Exim on
        # an image that has no cron. A server has the mail the user chooses:
        # cipi smtp, or cipi mailer.
        _cipi_apt_install -y -qq --no-install-recommends cron
    fi
    # shellcheck disable=SC2086
    _cipi_apt_install -y -qq \
        $os_pkgs curl wget nano vim git \
        zip unzip openssl expect apt-transport-https \
        ca-certificates gnupg lsb-release jq bc acl \
        logrotate cron htop ncdu bash-completion \
        unattended-upgrades apt-listchanges sqlite3

    echo -e "${GREEN}✓ Base packages${NC}"
}

# ── SWAP ──────────────────────────────────────────────────────

setup_swap() {
    step_msg "Configuring swap..."

    if [ -f /var/swap.1 ]; then
        echo -e "${GREEN}✓ Swap already configured${NC}"
        return
    fi

    local ram_mb
    ram_mb=$(free -m | awk '/^Mem:/{print $2}')
    local swap_mb=$((ram_mb * 2))
    [ "$swap_mb" -gt 4096 ] && swap_mb=4096
    [ "$swap_mb" -lt 1024 ] && swap_mb=1024

    dd if=/dev/zero of=/var/swap.1 bs=1M count=$swap_mb status=none
    chmod 600 /var/swap.1
    mkswap /var/swap.1 &>/dev/null
    swapon /var/swap.1
    echo '/var/swap.1 none swap sw 0 0' >> /etc/fstab

    echo 'vm.swappiness=10' >> /etc/sysctl.conf
    sysctl vm.swappiness=10 &>/dev/null

    echo -e "${GREEN}✓ Swap ${swap_mb}MB${NC}"
}

# ── SYSTEM ────────────────────────────────────────────────────

setup_system() {
    step_msg "Configuring system..."

    # Default editor: nano, unless one is set (/etc/environment, ~/.profile)
    cat > /etc/profile.d/cipi-env.sh <<'EOF'
export EDITOR="${EDITOR:-nano}"
export VISUAL="${VISUAL:-$EDITOR}"
EOF
    chmod +x /etc/profile.d/cipi-env.sh

    # MOTD
    cat > /etc/motd <<'EOF'

████ ████    ██████ ██ ██████  ██
████ █>_█   ██      ██ ██   ██ ██
            ██      ██ ██████  ██
████ ████   ██      ██ ██      ██
████ ████    ██████ ██ ██      ██

Ship Laravel. Own the server.

EOF

    echo -e "${GREEN}✓ System configured${NC}"
}

# ── SSH: COLLECT KEY (interactive, before long installs) ─────

# The keys that will open the cipi user. One is required; more can follow
# (a second machine, a colleague), each checked and shown with its
# fingerprint. SSH_PUBKEY (non-interactive) may hold several, one per line.
SSH_PUBKEYS=()

# How far SSH is locked down: high (the default — the cipi user with a key is
# the only way in) or low (SSH left as the server has it). Asked at the start;
# SSH_HARDENING=high|low in the environment answers it.
SSH_HARDENING="${SSH_HARDENING:-}"

# Which database server this machine gets: mariadb (the default) or none — the
# apps read their databases somewhere else. Asked at the start;
# DATABASE=mariadb|none in the environment answers it.
DATABASE="${DATABASE:-}"

# The port SSH answers on. 22 unless SSH_PORT=<1024-65535> in the environment
# says another (later: cipi ssh port <n>, which waits to be confirmed).
SSH_PORT="${SSH_PORT:-22}"
if ! [[ "$SSH_PORT" =~ ^[0-9]{2,5}$ ]] || { [[ "$SSH_PORT" != 22 ]] && { (( 10#$SSH_PORT < 1024 )) || (( 10#$SSH_PORT > 65535 )); }; }; then
    echo "SSH_PORT is 22, or 1024 to 65535: ${SSH_PORT}" >&2
    exit 1
fi

# The address this server is reached at. SERVER_IP=<address> in the environment
# says it (a server behind a NAT gateway or a load balancer); otherwise it is
# found: the public address, or the server's own on a private network.
SERVER_IP_GIVEN="${SERVER_IP:-}"
SERVER_IP=""
SERVER_IP_INTERNAL=""
SERVER_IP_KIND=""

# A terminal to ask on: this script's own stdin is the pipe from wget.
_has_tty() { [[ -r /dev/tty && -w /dev/tty ]] && (true < /dev/tty) 2>/dev/null; }

_ask_yn() {
    local a
    echo -en "  ${BOLD}$1${NC} [y/N] "
    read -r a < /dev/tty
    [[ "$a" =~ ^[Yy]$ ]]
}

# ── THE SERVER'S ADDRESS ──────────────────────────────────────

# A dotted IPv4 address, each part 0–255.
_ip4_valid() {
    local p
    [[ "${1:-}" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
    for p in "${BASH_REMATCH[@]:1}"; do (( 10#$p <= 255 )) || return 1; done
    return 0
}

# The public address, as the outside sees it. More than one service is asked,
# in order: a network that filters one usually lets another through. An answer
# that is not an address — an error page, a proxy's login form — is not taken.
# (lib/common.sh has the same list: CIPI_IP_SERVICES.)
_detect_public_ip() {
    local url ip
    for url in https://checkip.amazonaws.com https://api.ipify.org https://ipv4.icanhazip.com; do
        ip=$(curl -4 -fsS --connect-timeout 2 --max-time 4 "$url" 2>/dev/null | tr -d '[:space:]') || ip=""
        if _ip4_valid "$ip"; then printf '%s' "$ip"; return 0; fi
    done
    return 1
}

# The server's own address on its network: the one its default route leaves
# from (asked of the routing table — nothing is sent), else its first global
# address. On a private network — a VPC, a LAN — it is the one to reach it at.
_detect_internal_ip() {
    local ip
    ip=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n 1) || ip=""
    _ip4_valid "$ip" || { ip=$(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n 1) || ip=""; }
    _ip4_valid "$ip" || { ip=$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1) || ip=""; }
    _ip4_valid "$ip" || return 1
    printf '%s' "$ip"
}

# SERVER_IP, and how it was found (SERVER_IP_KIND): given, public, internal —
# or nothing, on a machine with no address at all.
detect_server_ip() {
    local pub
    SERVER_IP_INTERNAL=$(_detect_internal_ip) || SERVER_IP_INTERNAL=""
    if [[ -n "$SERVER_IP_GIVEN" ]]; then
        if ! _ip4_valid "$SERVER_IP_GIVEN"; then
            echo -e "  ${RED}SERVER_IP is not an IPv4 address: ${SERVER_IP_GIVEN}${NC}"
            exit 1
        fi
        SERVER_IP="$SERVER_IP_GIVEN"; SERVER_IP_KIND="given"
        return 0
    fi
    if pub=$(_detect_public_ip); then
        SERVER_IP="$pub"; SERVER_IP_KIND="public"
    elif [[ -n "$SERVER_IP_INTERNAL" ]]; then
        SERVER_IP="$SERVER_IP_INTERNAL"; SERVER_IP_KIND="internal"
    else
        SERVER_IP=""; SERVER_IP_KIND=""
    fi
    return 0
}

# What the plan and the summary say next to the address.
_server_ip_note() {
    case "$SERVER_IP_KIND" in
        given)    echo "as given (SERVER_IP)$([[ -n "$SERVER_IP_INTERNAL" && "$SERVER_IP_INTERNAL" != "$SERVER_IP" ]] && echo " — internal ${SERVER_IP_INTERNAL}")" ;;
        public)   [[ -n "$SERVER_IP_INTERNAL" && "$SERVER_IP_INTERNAL" != "$SERVER_IP" ]] && echo "public — internal ${SERVER_IP_INTERNAL}" ;;
        internal) echo "internal — no public address found: a server on a private network is reached from that network" ;;
    esac
    return 0
}

# ── SSH: HARDENING LEVEL (asked before the keys) ──────────────

# high — what Cipi has always done, and the default: root cannot log in over
#        SSH, passwords are off, the cipi user with a key is the only way in.
# low  — SSH is left as the server has it: who can log in, and how, is not
#        Cipi's to change. The cipi user and the rules for app users are added;
#        nothing is taken away. Chosen explicitly, never by default: an answer
#        that is not "low" (Enter, no terminal, nothing in the environment) is
#        high.
collect_ssh_hardening() {
    local a
    case "${SSH_HARDENING,,}" in
        high|1) SSH_HARDENING="high"; return 0 ;;
        low|2)  SSH_HARDENING="low";  return 0 ;;
        "")     ;;
        *)
            echo -e "  ${RED}SSH_HARDENING is high or low, not '${SSH_HARDENING}'${NC}"
            exit 1 ;;
    esac
    SSH_HARDENING="high"
    _has_tty || return 0
    echo ""
    echo -e "${BOLD}SSH hardening${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo -e "  How far Cipi locks down SSH on this server:"
    echo ""
    echo -e "  ${BOLD}1) High${NC} ${DIM}(default)${NC} — the ${BOLD}cipi${NC} user, with an SSH key, is the only way in."
    echo -e "     Root cannot log in over SSH and passwords are off (app users excepted)."
    echo ""
    echo -e "  ${BOLD}2) Low${NC} — SSH is left as this server has it: root and the other users keep"
    echo -e "     their login, passwords stay as they are. Cipi adds the cipi user and the"
    echo -e "     rules for app users, and takes nothing away. For a server you reach as root"
    echo -e "     through a bastion or a provider's tooling, or one on a private network."
    echo -e "     ${DIM}It can be raised later (cipi ssh hardening high); it is never lowered.${NC}"
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    while true; do
        echo -en "  ${BOLD}Level${NC} [1/2] ${DIM}(Enter = 1, high)${NC}: "
        read -r a < /dev/tty
        case "${a,,}" in
            ""|1|high) SSH_HARDENING="high"; break ;;
            2|low)     SSH_HARDENING="low";  break ;;
            *) echo -e "  ${YELLOW}1 (high) or 2 (low).${NC}" ;;
        esac
    done
    echo -e "  ${GREEN}✓ SSH hardening: ${SSH_HARDENING}${NC}"
}

_ssh_key_clean() { printf '%s' "$1" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'; }
_ssh_key_valid() { printf '%s\n' "$1" | grep -qE '^(ssh-(rsa|ed25519)|ecdsa-sha2-\S+) '; }

# "ssh-ed25519 · SHA256:… · comment"
_ssh_key_describe() {
    local fp comment
    fp=$(printf '%s\n' "$1" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}') || fp=""
    comment=$(printf '%s\n' "$1" | awk '{$1=$2=""; print}' | xargs)
    printf '%s · %s%s' "$(printf '%s\n' "$1" | awk '{print $1}')" "${fp:-?}" "${comment:+ · ${comment}}"
}

# Adds a key to SSH_PUBKEYS: 0 added, 1 empty or not a public key, 2 already there.
_ssh_key_add() {
    local k e
    k=$(_ssh_key_clean "$1")
    [[ -n "$k" ]] && _ssh_key_valid "$k" || return 1
    for e in ${SSH_PUBKEYS[@]+"${SSH_PUBKEYS[@]}"}; do
        [[ "$e" == "$k" ]] && return 2
    done
    SSH_PUBKEYS+=("$k")
    return 0
}

collect_ssh_keys() {
    echo ""
    echo -e "${BOLD}SSH Security Setup${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    if [[ "$SSH_HARDENING" == "low" ]]; then
        echo -e "  SSH stays as this server has it (hardening: low)."
        echo -e "  A ${BOLD}cipi${NC} user will be created beside the logins the server already has."
        echo -e "  A key for it is optional: with none, you keep reaching the server as you do"
        echo -e "  now, and can add one later (${CYAN}cipi ssh add${NC})."
    else
        echo -e "  Cipi disables root SSH login and password authentication."
        echo -e "  A ${BOLD}cipi${NC} user will be created as the only SSH entry point."
        echo -e "  You will need an SSH public key to access the server — one at least;"
        echo -e "  you can add more (another machine, a colleague) before the install starts."
    fi
    echo ""
    echo -e "  ${BOLD}If you already have one${NC}, paste it below."
    echo -e "  Accepted formats: ${CYAN}ssh-rsa${NC}, ${CYAN}ssh-ed25519${NC}, ${CYAN}ecdsa-sha2-*${NC}"
    echo ""
    echo -e "  ${BOLD}If you need to generate one${NC} (on your local machine):"
    echo -e "  ${DIM}ssh-keygen -t ed25519${NC}"
    echo -e "  ${DIM}cat ~/.ssh/id_ed25519.pub${NC}"
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""

    local key rc
    if [[ -n "${SSH_PUBKEY:-}" ]]; then
        while IFS= read -r key; do
            [[ -n "$(_ssh_key_clean "$key")" ]] || continue
            _ssh_key_add "$key" && rc=0 || rc=$?
            case $rc in
                0) echo -e "  ${GREEN}✓${NC} $(_ssh_key_describe "${SSH_PUBKEYS[${#SSH_PUBKEYS[@]}-1]}")" ;;
                1) echo -e "  ${RED}Invalid SSH_PUBKEY line. Each key must start with ssh-rsa, ssh-ed25519, or ecdsa-sha2-*${NC}"; exit 1 ;;
                2) echo -e "  ${DIM}duplicate key skipped${NC}" ;;
            esac
        done <<< "$SSH_PUBKEY"
        if [[ ${#SSH_PUBKEYS[@]} -eq 0 ]]; then
            echo -e "  ${RED}SSH_PUBKEY holds no key${NC}"
            exit 1
        fi
        echo -e "  ${GREEN}✓ ${#SSH_PUBKEYS[@]} SSH key(s) provided via environment${NC}"
    else
        if ! _has_tty; then
            if [[ "$SSH_HARDENING" == "low" ]]; then
                echo -e "  ${DIM}No terminal, no SSH_PUBKEY: the cipi user gets no key (later: cipi ssh add)${NC}"
                return 0
            fi
            echo -e "  ${RED}No terminal to ask for the key. Pass it in the environment:${NC}"
            echo -e "  ${DIM}SSH_PUBKEY=\"ssh-ed25519 AAAA…\" wget -O - https://cipi.sh/setup.sh | bash${NC}"
            exit 1
        fi
        while true; do
            if [[ ${#SSH_PUBKEYS[@]} -gt 0 ]]; then
                if ! _ask_yn "Add another SSH public key?"; then
                    break
                fi
                echo -en "  ${BOLD}Paste the SSH public key:${NC} "
            elif [[ "$SSH_HARDENING" == "low" ]]; then
                echo -en "  ${BOLD}Paste your SSH public key${NC} ${DIM}(Enter = none)${NC}${BOLD}:${NC} "
            else
                echo -en "  ${BOLD}Paste your SSH public key:${NC} "
            fi
            read -r key < /dev/tty
            # Low hardening: the key is optional, and Enter on the first one skips it.
            if [[ "$SSH_HARDENING" == "low" && ${#SSH_PUBKEYS[@]} -eq 0 && -z "$(_ssh_key_clean "$key")" ]]; then
                echo -e "  ${DIM}No key: the cipi user gets none (later: cipi ssh add)${NC}"
                return 0
            fi
            _ssh_key_add "$key" && rc=0 || rc=$?
            case $rc in
                0) echo -e "  ${GREEN}✓ Key ${#SSH_PUBKEYS[@]}:${NC} $(_ssh_key_describe "${SSH_PUBKEYS[${#SSH_PUBKEYS[@]}-1]}")" ;;
                1)
                    if [[ -z "$(_ssh_key_clean "$key")" ]]; then
                        [[ ${#SSH_PUBKEYS[@]} -eq 0 ]] \
                            && echo -e "  ${RED}An SSH public key is required.${NC}" \
                            || echo -e "  ${YELLOW}Nothing pasted.${NC}"
                    else
                        echo -e "  ${RED}Invalid key format. Must start with ssh-rsa, ssh-ed25519, or ecdsa-sha2-*${NC}"
                    fi ;;
                2) echo -e "  ${YELLOW}That key is already in the list.${NC}" ;;
            esac
        done
    fi

    echo ""
    echo -e "${GREEN}✓ ${#SSH_PUBKEYS[@]} SSH key(s) accepted${NC}"
}

# ── DATABASE SERVER (asked before anything is installed) ──────

# mariadb — what Cipi has always done, and the default: a server on port 3306,
#           and a database of its own for every app.
# none    — no database server on this machine: the apps read theirs elsewhere,
#           and the memory MariaDB would take stays with them. Until this was
#           asked, such a server was installed with MariaDB and then had it
#           removed (cipi db uninstall mariadb --remove). Chosen explicitly:
#           Enter, no terminal and nothing in the environment are mariadb.
collect_database() {
    local a
    case "${DATABASE,,}" in
        mariadb|1) DATABASE="mariadb"; return 0 ;;
        none|2)    DATABASE="none";    return 0 ;;
        "")        ;;
        *)
            echo -e "  ${RED}DATABASE is mariadb or none, not '${DATABASE}'${NC}"
            exit 1 ;;
    esac
    DATABASE="mariadb"
    _has_tty || return 0
    echo ""
    echo -e "${BOLD}Database server${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo -e "  Where the databases of your apps live:"
    echo ""
    echo -e "  ${BOLD}1) MariaDB${NC} ${DIM}(default)${NC} — on this server. Each app gets a database and a user"
    echo -e "     of its own when it is created."
    echo ""
    echo -e "  ${BOLD}2) None${NC} — no database server on this machine: the apps read theirs somewhere"
    echo -e "     else. A managed database (Amazon RDS and the like), another server, or one"
    echo -e "     you manage with Mario (${CYAN}https://mario.web.ap.it${NC}). You write its address and"
    echo -e "     its password in the .env of each app."
    echo -e "     ${DIM}A server here can be added later: cipi db install mariadb${NC}"
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    while true; do
        echo -en "  ${BOLD}Database${NC} [1/2] ${DIM}(Enter = 1, MariaDB)${NC}: "
        read -r a < /dev/tty
        case "${a,,}" in
            ""|1|mariadb) DATABASE="mariadb"; break ;;
            2|none)       DATABASE="none";    break ;;
            *) echo -e "  ${YELLOW}1 (MariaDB) or 2 (none).${NC}" ;;
        esac
    done
    if [[ "$DATABASE" == "none" ]]; then
        echo -e "  ${GREEN}✓ Database: none on this server${NC}"
    else
        echo -e "  ${GREEN}✓ Database: MariaDB${NC}"
    fi
}

# ── PLAN ──────────────────────────────────────────────────────

# What the installer is about to do, before it touches the machine, and the
# chance to stop. The passwords do not exist yet: they are generated during
# the install and shown once at the end, where the installer waits until
# they are saved.
confirm_plan() {
    detect_server_ip
    local os k ip_note
    os=$(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-$(cipi_os_name)}")
    ip_note=$(_server_ip_note)

    clear
    echo ""
    echo -e "${BOLD}What will be set up${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo -e "  ${BOLD}Server${NC}"
    echo -e "  IP:             ${CYAN}${SERVER_IP:-unknown}${NC}${ip_note:+ ${DIM}(${ip_note})${NC}}"
    echo -e "  Hostname:       ${CYAN}$(hostname)${NC}"
    echo -e "  OS:             ${CYAN}${os}${NC}"
    echo ""
    echo -e "  ${BOLD}SSH access${NC}"
    if [[ "$SSH_HARDENING" == "low" ]]; then
        echo -e "  Hardening:      ${YELLOW}low${NC} — SSH is left as this server has it"
        echo -e "  User:           ${CYAN}cipi${NC} — added, sudo for every cipi command"
        for k in ${SSH_PUBKEYS[@]+"${SSH_PUBKEYS[@]}"}; do
            echo -e "  Key:            ${CYAN}$(_ssh_key_describe "$k")${NC}"
        done
        [[ ${#SSH_PUBKEYS[@]} -gt 0 ]] || echo -e "  Key:            ${DIM}none — the cipi user cannot log in until one is added (cipi ssh add)${NC}"
        echo -e "  Root:           ${YELLOW}unchanged${NC} — its SSH login and its password are not touched"
        echo -e "  Passwords:      ${YELLOW}unchanged${NC} for SSH — as the server has them"
    else
        echo -e "  Hardening:      ${GREEN}high${NC}"
        echo -e "  User:           ${CYAN}cipi${NC} — key only, sudo for every cipi command"
        for k in "${SSH_PUBKEYS[@]}"; do
            echo -e "  Key:            ${CYAN}$(_ssh_key_describe "$k")${NC}"
        done
        echo -e "  Root:           ${RED}no SSH login${NC} — ssh cipi@${SERVER_IP:-<ip>}, then su root"
        echo -e "  Passwords:      ${RED}off${NC} for SSH (app users excepted)"
    fi
    echo ""
    echo -e "  ${BOLD}Stack${NC}"
    if [[ "$DATABASE" == "none" ]]; then
        echo -e "  Nginx · PHP ${PHP_DEFAULT} (FPM) · Composer · Deployer · Node.js 22 · Supervisor"
    else
        echo -e "  Nginx · MariaDB 11.4 · PHP ${PHP_DEFAULT} (FPM) · Composer · Deployer · Node.js 22 · Supervisor"
    fi
    echo -e "  Valkey · Certbot · UFW (22, 80, 443) + fail2ban · swap · unattended security updates"
    if [[ "$DATABASE" == "none" ]]; then
        echo ""
        echo -e "  ${BOLD}Database${NC}"
        echo -e "  ${YELLOW}None on this server${NC} — the apps read theirs elsewhere (only the client is installed)"
    fi
    echo ""
    echo -e "  ${BOLD}Generated during the install, shown once at the end${NC}"
    if [[ "$DATABASE" == "none" && "$SSH_HARDENING" == "low" ]]; then
        echo -e "  Valkey password ${DIM}(root keeps the password it has)${NC}"
    elif [[ "$DATABASE" == "none" ]]; then
        echo -e "  root password · Valkey password"
    elif [[ "$SSH_HARDENING" == "low" ]]; then
        echo -e "  MariaDB root password · Valkey password ${DIM}(root keeps the password it has)${NC}"
    else
        echo -e "  root password · MariaDB root password · Valkey password"
    fi
    echo -e "  ${YELLOW}Have a password manager ready: the installer waits until you confirm they are saved.${NC}"
    echo ""
    echo -e "  ${DIM}Optional, offered at the end or later: panel API (cipi api), web GUI (cipi gui).${NC}"
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    if ! _has_tty; then
        echo -e "  ${DIM}No terminal — proceeding.${NC}"
        return 0
    fi
    local a
    echo -en "  ${BOLD}Proceed with the installation?${NC} [Y/n] "
    read -r a < /dev/tty
    if [[ "$a" =~ ^[Nn] ]]; then
        echo ""
        echo -e "  ${YELLOW}Installation cancelled. Nothing was changed.${NC}"
        echo ""
        exit 0
    fi
}

# ── SSH HARDENING (applied after base packages are installed) ─

setup_ssh() {
    # Low hardening (chosen at the start, never the default): SSH is left as
    # the server has it. Everything below that decides who can log in, and
    # how, is skipped for it and for it alone; what high does is unchanged.
    local low=false
    [[ "$SSH_HARDENING" == "low" ]] && low=true
    if [ "$low" = true ]; then
        step_msg "SSH (hardening: low)..."
    else
        step_msg "SSH Hardening..."
    fi

    # 1. Set root password (32 chars, random). Not with low hardening: root
    # keeps the login it has, and the password that goes with it.
    local ROOT_PASS=""
    if [ "$low" = false ]; then
        ROOT_PASS=$(openssl rand -base64 64 | tr -dc 'a-zA-Z0-9' | head -c 40)
        echo "root:${ROOT_PASS}" | chpasswd
    fi

    # Save root password in server.json (create if missing)
    mkdir -p /etc/cipi
    # A server installed from 5.9.0 on starts with SSH/SFTP from outside off
    # for app users (`cipi ssh apps enable <app>` or `enable --all` opens it;
    # deploys go through ssh localhost and are not affected). Only on a first
    # install: a server.json that is already there keeps what it says, and a
    # server installed before keeps its default, enabled.
    local fresh_server=false
    [ -f /etc/cipi/server.json ] || { echo '{}' > /etc/cipi/server.json; fresh_server=true; }
    local tmp
    tmp=$(mktemp)
    # With it: the hardening level (cipi ssh hardening), and the address the
    # operator gave for this server, when one was given (cipi server ip).
    local level="high"
    [ "$low" = true ] && level="low"
    if [ "$fresh_server" = true ]; then
        jq --arg p "$ROOT_PASS" --arg h "$level" --arg ip "$SERVER_IP_GIVEN" \
            '. + {app_ssh_default: "disabled", ssh_hardening: $h}
               + (if $p != "" then {root_password: $p} else {} end)
               + (if $ip != "" then {server_ip: $ip} else {} end)' /etc/cipi/server.json > "$tmp"
    else
        jq --arg p "$ROOT_PASS" --arg h "$level" --arg ip "$SERVER_IP_GIVEN" \
            '. + {ssh_hardening: $h}
               + (if $p != "" then {root_password: $p} else {} end)
               + (if $ip != "" then {server_ip: $ip} else {} end)' /etc/cipi/server.json > "$tmp"
    fi
    mv "$tmp" /etc/cipi/server.json
    chmod 600 /etc/cipi/server.json

    # 2. Create cipi user
    local CIPI_PASS
    CIPI_PASS=$(openssl rand -base64 64 | tr -dc 'a-zA-Z0-9' | head -c 40)
    useradd -m -s /bin/bash cipi 2>/dev/null || true
    echo "cipi:${CIPI_PASS}" | chpasswd
    usermod -aG sudo cipi

    # SSH access groups
    groupadd -f cipi-ssh
    groupadd -f cipi-apps
    # App users without SSH/SFTP from outside (cipi ssh apps): see the Match
    # block below and lib/ssh.sh.
    groupadd -f cipi-nossh
    usermod -aG cipi-ssh cipi

    # 2. The owner's keys (interactive login): every key accepted at the start
    mkdir -p /home/cipi/.ssh
    if [[ ${#SSH_PUBKEYS[@]} -gt 0 ]]; then
        printf '%s\n' "${SSH_PUBKEYS[@]}" > /home/cipi/.ssh/authorized_keys
    else
        # Low hardening without a key: none yet (cipi ssh add).
        : > /home/cipi/.ssh/authorized_keys
    fi
    chmod 700 /home/cipi/.ssh
    chmod 600 /home/cipi/.ssh/authorized_keys

    # 3. Generate server-to-server keypair (used by cipi sync push)
    if [ ! -f /home/cipi/.ssh/id_ed25519 ]; then
        ssh-keygen -t ed25519 -C "cipi@$(hostname)" -f /home/cipi/.ssh/id_ed25519 -N "" -q
    fi
    chmod 600 /home/cipi/.ssh/id_ed25519
    chmod 644 /home/cipi/.ssh/id_ed25519.pub

    chown -R cipi:cipi /home/cipi/.ssh

    # 4. Allow cipi to run cipi CLI as root without password
    # SSH_CLIENT/SSH_CONNECTION survive sudo so `cipi crowdsec enable` can
    # allowlist the session it is typed from. Without them PermitRootLogin=no
    # plus `sudo cipi` means the operator's own IP is never allowlisted.
    # EDITOR: cipi app env, auth edit and nginx edit open the editor it names.
    cat > /etc/sudoers.d/cipi-sudo <<'SUDOEOF'
Defaults:cipi env_keep += "SSH_USER_AUTH SSH_CLIENT SSH_CONNECTION EDITOR"
cipi ALL=(root) NOPASSWD: /usr/local/bin/cipi *
SUDOEOF
    chmod 440 /etc/sudoers.d/cipi-sudo

    # 5. Harden sshd_config
    local SSHD="/etc/ssh/sshd_config"
    cp "$SSHD" "${SSHD}.bak.$(date +%s)"

    # Apply settings (replace if exists, append if not)
    local -A ssh_settings=(
        [PermitRootLogin]="no"
        [PasswordAuthentication]="no"
        [PubkeyAuthentication]="yes"
        [PermitEmptyPasswords]="no"
        [MaxAuthTries]="3"
        [LoginGraceTime]="20"
        [X11Forwarding]="no"
        [AllowGroups]="cipi-ssh cipi-apps"
        [ExposeAuthInfo]="yes"
    )
    # Low hardening: the three settings that decide who can log in, and how,
    # are not written — nor the two that make a password harder to type in
    # time. What is left takes no login away from anyone.
    if [ "$low" = true ]; then
        unset 'ssh_settings[PermitRootLogin]' 'ssh_settings[PasswordAuthentication]' 'ssh_settings[AllowGroups]' \
              'ssh_settings[MaxAuthTries]' 'ssh_settings[LoginGraceTime]'
    fi

    for key in "${!ssh_settings[@]}"; do
        local val="${ssh_settings[$key]}"
        if grep -qE "^#?\s*${key}\b" "$SSHD"; then
            sed -i "s/^#*\s*${key}\b.*/${key} ${val}/" "$SSHD"
        else
            echo "${key} ${val}" >> "$SSHD"
        fi
    done

    if [ "$low" = false ]; then
        # Remove legacy AllowUsers if present (replaced by AllowGroups)
        sed -i '/^AllowUsers/d' "$SSHD"
    else
        # A server that already limits SSH to some groups keeps its list, with
        # Cipi's two added: the deploy of every app runs over ssh localhost as
        # the app's user. A list of users cannot be added to the same way
        # (apps come and go): said, and left as it is.
        local g
        if grep -qE '^[[:space:]]*AllowGroups[[:space:]]' "$SSHD"; then
            for g in cipi-ssh cipi-apps; do
                grep -qE "^[[:space:]]*AllowGroups([[:space:]]+[^[:space:]]+)*[[:space:]]+${g}([[:space:]]|\$)" "$SSHD" \
                    || sed -i -E "0,/^([[:space:]]*AllowGroups[[:space:]].*)\$/s//\\1 ${g}/" "$SSHD"
            done
            echo -e "${YELLOW}! sshd_config limits SSH to some groups (AllowGroups): cipi-ssh and cipi-apps were added to the list${NC}"
        fi
        if grep -qE '^[[:space:]]*AllowUsers[[:space:]]' "$SSHD"; then
            echo -e "${YELLOW}! sshd_config limits SSH to some users (AllowUsers): the cipi user and the app users are not in it.${NC}"
            echo -e "${YELLOW}  Deploys (ssh localhost as the app's user) are refused until that line names them or goes.${NC}"
        fi
    fi

    # App users. The server's SSH keys (the cipi user's, `cipi ssh add`) also
    # open a shell as any app user: sshd asks this command for them at every
    # login. lib/cipi-ssh-keys.sh is the same file, installed over this one
    # with the rest of Cipi a few steps below.
    cat > /usr/local/bin/cipi-ssh-keys <<'KEYSEOF'
#!/bin/sh
# Cipi — the server's SSH keys, for sshd (AuthorizedKeysCommand, run as cipi).
f=/home/cipi/.ssh/authorized_keys
[ -r "$f" ] || exit 0
exec cat "$f"
KEYSEOF
    chown root:root /usr/local/bin/cipi-ssh-keys
    chmod 755 /usr/local/bin/cipi-ssh-keys

    # The section `cipi ssh apps` manages — the same text lib/ssh.sh writes
    # (_ssh_apps_section), and rewrites on every update:
    #   cipi-nossh (SSH access disabled, the default for new apps): from
    #   outside, the server's keys and nothing else; from the server itself
    #   as before (deploys run over ssh localhost);
    #   cipi-apps (enabled): password, the app's own keys, the server's keys.
    # A server that already has Cipi's older blocks is left to the migration.
    if ! grep -qE '^# >>> cipi ssh apps|^[[:space:]]*Match Group cipi-(apps|nossh)' "$SSHD"; then
        cat >> "$SSHD" <<'MATCHEOF'

# >>> cipi ssh apps — managed by Cipi, rewritten on update: put your own rules above
# The server's SSH keys (cipi ssh list) open a shell as any app user. An app
# with SSH access disabled (group cipi-nossh) accepts nothing else from
# outside; one with access enabled also takes its password and its own keys.
Match Group cipi-nossh Address *,!127.0.0.1,!::1
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    AuthenticationMethods publickey
    AuthorizedKeysFile none
    AuthorizedKeysCommand /usr/local/bin/cipi-ssh-keys %u
    AuthorizedKeysCommandUser cipi
Match Group cipi-nossh Address 127.0.0.1,::1
    PasswordAuthentication yes
Match Group cipi-apps
    PasswordAuthentication yes
    AuthorizedKeysCommand /usr/local/bin/cipi-ssh-keys %u
    AuthorizedKeysCommandUser cipi
# <<< cipi ssh apps
MATCHEOF
        # A section sshd does not accept must not stop SSH from coming back:
        # it goes, the one rule every sshd takes stays — and the default
        # goes back to enabled, so that what `cipi app create` says about a
        # new app is true.
        if ! sshd -t -f "$SSHD" >/dev/null 2>&1 && ! /usr/sbin/sshd -t -f "$SSHD" >/dev/null 2>&1; then
            sed -i '/^# >>> cipi ssh apps/,$d' "$SSHD"
            cat >> "$SSHD" <<'MATCHEOF'
Match Group cipi-apps
    PasswordAuthentication yes
MATCHEOF
            if [ "$fresh_server" = true ]; then
                tmp=$(mktemp)
                if jq 'del(.app_ssh_default)' /etc/cipi/server.json > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
                    mv "$tmp" /etc/cipi/server.json
                    chmod 600 /etc/cipi/server.json
                else
                    rm -f "$tmp"
                fi
                fresh_server=false
            fi
            echo -e "${YELLOW}! sshd refused Cipi's rules for app users — they keep SSH/SFTP from outside with their password (later: cipi ssh apps sync)${NC}"
        fi
    fi

    # 5b. The port, when another than 22 was asked for (SSH_PORT=): a file of
    # Cipi's own — the one `cipi ssh port` keeps — and the Port lines of the
    # other files marked, since sshd answers every one it reads. A
    # configuration sshd refuses with it goes back to 22.
    if [ "$SSH_PORT" != 22 ]; then
        mkdir -p /etc/ssh/sshd_config.d
        printf '%s\n' "# Written by Cipi (cipi ssh port). sshd answers every Port line it reads." "Port ${SSH_PORT}" > /etc/ssh/sshd_config.d/00-cipi-port.conf
        chmod 644 /etc/ssh/sshd_config.d/00-cipi-port.conf
        for f in "$SSHD" /etc/ssh/sshd_config.d/*.conf; do
            [ -f "$f" ] && [ "$f" != /etc/ssh/sshd_config.d/00-cipi-port.conf ] || continue
            sed -i -E 's/^([[:space:]]*[Pp][Oo][Rr][Tt][[:space:]]+[0-9]+.*)$/#cipi-ssh-port# \1/' "$f"
        done
        if ! sshd -t >/dev/null 2>&1 && ! /usr/sbin/sshd -t >/dev/null 2>&1; then
            rm -f /etc/ssh/sshd_config.d/00-cipi-port.conf
            for f in "$SSHD" /etc/ssh/sshd_config.d/*.conf; do [ -f "$f" ] && sed -i -E 's/^#cipi-ssh-port# //' "$f"; done
            echo -e "${YELLOW}! sshd refused port ${SSH_PORT} — SSH stays on 22 (later: cipi ssh port ${SSH_PORT})${NC}"
            SSH_PORT=22
        else
            printf '{"port":%s,"changed_at":"%s"}\n' "$SSH_PORT" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > /etc/cipi/ssh-port.json 2>/dev/null && chmod 600 /etc/cipi/ssh-port.json || true
        fi
    fi

    # 6. Restart SSH (with systemd's socket — Ubuntu 24.04 and later — the
    # socket is made again from sshd's configuration, for the port)
    systemctl daemon-reload >/dev/null 2>&1 || true
    if [ "$SSH_PORT" != 22 ] && systemctl is-active --quiet ssh.socket 2>/dev/null; then systemctl restart ssh.socket || true; fi
    systemctl restart ssh || systemctl restart sshd

    if [ "$low" = true ]; then
        echo -e "${GREEN}✓ SSH: hardening low — root and the logins this server had are unchanged; cipi user added (${#SSH_PUBKEYS[@]} key(s))${NC}"
        echo -e "  ${DIM}Raise it when you can: cipi ssh hardening high${NC}"
    elif [ "$fresh_server" = true ]; then
        echo -e "${GREEN}✓ SSH hardened (key-only for cipi; app users: no SSH/SFTP from outside until 'cipi ssh apps enable <app>')${NC}"
    else
        echo -e "${GREEN}✓ SSH hardened (key-only for cipi, password for app users)${NC}"
    fi
}

# ── NGINX ─────────────────────────────────────────────────────

install_nginx() {
    step_msg "Installing Nginx..."

    # nginx.org mainline, not the distribution's nginx: it is the stream
    # `cipi autoupdate` follows every night, and the one whose version says
    # which security fixes are in (nginx_security_floor, lib/common.sh).
    # The same repository, key and pin as nginx_setup_mainline_repo in
    # lib/nginx.sh — written out here because /opt/cipi/lib is not installed
    # yet at this step.
    local keyring_pkg=ubuntu-keyring
    [ "$CIPI_OS" = debian ] && keyring_pkg=debian-archive-keyring
    _cipi_apt_install -y -qq curl gnupg2 ca-certificates lsb-release "$keyring_pkg"
    local nginx_keyring=/usr/share/keyrings/nginx-archive-keyring.gpg
    if ! curl -fsSL --retry 3 https://nginx.org/keys/nginx_signing.key \
            | gpg --dearmor > "${nginx_keyring}.tmp" || [[ ! -s "${nginx_keyring}.tmp" ]]; then
        rm -f "${nginx_keyring}.tmp"
        echo -e "${RED}✗ Could not download the nginx.org signing key (https://nginx.org/keys/nginx_signing.key)${NC}"
        exit 1
    fi
    chmod 644 "${nginx_keyring}.tmp"
    mv -f "${nginx_keyring}.tmp" "$nginx_keyring"
    echo "deb [signed-by=${nginx_keyring}] \
https://nginx.org/packages/mainline/${CIPI_OS} $(lsb_release -cs) nginx" \
        > /etc/apt/sources.list.d/nginx.list
    echo -e "Package: *\nPin: origin nginx.org\nPin: release o=nginx\nPin-Priority: 900\n" \
        > /etc/apt/preferences.d/99nginx
    _cipi_apt_update -qq
    _cipi_apt_install -y -qq nginx

    # The distribution's own package would install just as quietly if the
    # repository above were unreachable or had nothing for this release.
    # Debian's has no mark of its own (1.26.3-3+deb13u8): nginx.org's ends with
    # the codename (1.31.9-1~trixie).
    local nginx_pkg
    nginx_pkg=$(dpkg-query -W -f='${Version}' nginx 2>/dev/null || true)
    if [[ "$nginx_pkg" =~ -[0-9]+ubuntu[0-9] || ( "$CIPI_OS" == debian && "$nginx_pkg" != *"~$(lsb_release -cs)" ) ]]; then
        echo -e "${RED}✗ apt installed the $(cipi_os_name) archive's nginx (${nginx_pkg}), not nginx.org mainline — check https://nginx.org/packages/mainline/${CIPI_OS}/ for $(lsb_release -cs)${NC}"
        exit 1
    fi

    # nginx.org packages use conf.d/ only — Cipi expects sites-available/sites-enabled.
    mkdir -p /etc/nginx/sites-available /etc/nginx/sites-enabled /var/www/html
    rm -f /etc/nginx/conf.d/default.conf

    local CPU_CORES
    CPU_CORES=$(nproc)

    cat > /etc/nginx/nginx.conf <<NGINXEOF
user www-data;
worker_processes ${CPU_CORES};
# Headroom for long-lived connections: a WebSocket holds two nginx connections
# (browser side and upstream side) and a descriptor each for as long as it is
# open, and the stock 1024 soft limit caps a Reverb app at a few hundred
# clients. See _ensure_nginx_ws_limits in lib/common.sh, which applies the same
# two values to servers installed before this was the default.
worker_rlimit_nofile 65535;
pid /run/nginx.pid;

events {
    worker_connections 8192;
    multi_accept on;
}

http {
    sendfile on;
    tcp_nopush on;
    tcp_nodelay on;
    keepalive_timeout 65;
    types_hash_max_size 2048;
    server_names_hash_bucket_size 64;
    server_tokens off;
    max_headers 1000;

    include /etc/nginx/mime.types;
    default_type application/octet-stream;

    access_log /var/log/nginx/access.log;
    error_log /var/log/nginx/error.log;

    gzip on;
    gzip_vary on;
    gzip_proxied any;
    gzip_comp_level 6;
    gzip_types text/plain text/css text/xml text/javascript
               application/json application/javascript application/xml+rss
               application/rss+xml font/truetype font/opentype
               application/vnd.ms-fontobject image/svg+xml;

    client_max_body_size 256M;
    fastcgi_read_timeout 300;

    limit_req_zone \$binary_remote_addr zone=global:10m rate=30r/s;

    map \$http_upgrade \$connection_upgrade {
        default upgrade;
        ''      close;
    }

    include /etc/nginx/conf.d/*.conf;
    include /etc/nginx/sites-enabled/*;
}
NGINXEOF

    cat > /etc/nginx/sites-available/default <<'EOF'
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    root /var/www/html;
    index index.html;
    server_name _;
    server_tokens off;

    # All requests serve the Server Up page (no 404 leaks)
    location / {
        rewrite ^ /index.html break;
    }
}
EOF

    cat > /var/www/html/index.html <<'EOF'
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>SERVER UP</title>
    <meta name="robots" content="noindex, nofollow">
    <link rel="icon" type="image/svg+xml"
        href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 100 100'%3E%3Ccircle cx='50' cy='50' r='45' fill='%2322c55e'/%3E%3C/svg%3E">
    <style>
        * { margin: 0; padding: 0; box-sizing: border-box; }
        body {
            font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Oxygen, Ubuntu, Cantarell, sans-serif;
            background: #ffffff;
            min-height: 100vh;
            display: flex;
            justify-content: center;
            align-items: center;
            color: #1a1a1a;
        }
        .container { text-align: center; animation: fadeIn 1s ease-in; }
        .server-container { position: relative; margin-bottom: 0.3rem; }
        .server-svg { width: 250px; height: 100px; }
        .led {
            fill: #22c55e;
            filter: drop-shadow(0 0 4px rgba(34, 197, 94, 0.9));
            animation: pulseFixed 2s ease-in-out infinite;
        }
        circle.led:nth-of-type(1) { animation-delay: 0s; animation-duration: 2s; }
        circle.led:nth-of-type(2) { animation-delay: 0.6s; animation-duration: 2.3s; }
        @keyframes pulseFixed {
            0%, 100% { opacity: 0.3; filter: drop-shadow(0 0 2px rgba(34, 197, 94, 0.3)); }
            50%       { opacity: 1;   filter: drop-shadow(0 0 6px rgba(34, 197, 94, 1)); }
        }
        .status-text {
            font-size: 1.5rem;
            font-weight: 300;
            letter-spacing: 4px;
            text-transform: uppercase;
            color: #666;
            margin-top: -0.5rem;
            animation: fadeInUp 1s ease-out 0.3s both;
        }
        .host-text {
            font-size: 0.75rem;
            font-weight: 400;
            color: #999;
            margin-top: 0.5rem;
            animation: fadeInUp 1s ease-out 0.5s both;
        }
        @keyframes fadeIn { from { opacity: 0; } to { opacity: 1; } }
        @keyframes fadeInUp {
            from { opacity: 0; transform: translateY(20px); }
            to   { opacity: 1; transform: translateY(0); }
        }
        @media (max-width: 600px) {
            .server-svg { width: 200px; height: 80px; }
            .status-text { font-size: 1.2rem; letter-spacing: 3px; }
        }
    </style>
</head>
<body>
    <div class="container">
        <div class="server-container">
            <svg class="server-svg" viewBox="0 0 250 100" xmlns="http://www.w3.org/2000/svg">
                <rect x="25" y="27.5" width="200" height="45" rx="4" fill="none" stroke="#1a1a1a" stroke-width="2.5" />
                <rect x="35" y="35.5" width="180" height="29" rx="2" fill="none" stroke="#1a1a1a" stroke-width="1.5" />
                <circle cx="50" cy="50" r="6" fill="none" stroke="#999" stroke-width="1.5" />
                <path d="M 50 46 L 50 50" stroke="#999" stroke-width="1.5" stroke-linecap="round" />
                <circle class="led" cx="185" cy="50" r="3.5" />
                <circle class="led" cx="200" cy="50" r="3.5" />
            </svg>
        </div>
        <div class="status-text">Server Up</div>
        <div class="host-text" id="host-label"></div>
    </div>
    <script>
        var h = window.location.hostname;
        var isIP = /^(\d{1,3}\.){3}\d{1,3}$/.test(h) || /^[0-9a-fA-F:]+$/.test(h);
        document.getElementById('host-label').textContent = isIP ? h : h + ' is not configured';
    </script>
</body>
</html>
EOF

    ln -sf /etc/nginx/sites-available/default /etc/nginx/sites-enabled/default
    rm -f /etc/nginx/sites-enabled/default.bak

    # Catch-all for HTTPS. The "default" site above claims :80, but :443 had no
    # default server: an HTTPS request carrying a Host that matches no app fell
    # through to whichever vhost nginx loaded first. With a wildcard
    # multi-tenant app that means its tenant resolver receives a hostname it
    # cannot parse. Close those connections instead (cipi nginx default-server).
    cat > /etc/nginx/sites-available/000-cipi-default <<'EOF'
# Managed by Cipi — catch-all for requests matching no app.
# Disable with: cipi nginx default-server off

server {
    listen 443 ssl default_server;
    listen [::]:443 ssl default_server;
    server_name _;
    ssl_reject_handshake on;
    access_log off;
    return 444;
}
EOF
    ln -sf /etc/nginx/sites-available/000-cipi-default /etc/nginx/sites-enabled/000-cipi-default
    if ! nginx -t >/dev/null 2>&1; then
        rm -f /etc/nginx/sites-enabled/000-cipi-default /etc/nginx/sites-available/000-cipi-default
    fi

    systemctl restart nginx
    systemctl enable nginx

    echo -e "${GREEN}✓ Nginx${NC}"
}

# ── FIREWALL & FAIL2BAN ──────────────────────────────────────

install_firewall() {
    step_msg "Installing firewall & fail2ban..."

    _cipi_apt_install -y -qq fail2ban ufw

    cat > /etc/fail2ban/jail.local <<'EOF'
[DEFAULT]
bantime = 86400
findtime = 3600
maxretry = 3
banaction = iptables-multiport
bantime.increment = true
bantime.factor = 2
bantime.maxtime = 604800

[sshd]
enabled = true
port = ssh
logpath = /var/log/auth.log
maxretry = 3

[recidive]
enabled = true
logpath = /var/log/fail2ban.log
bantime = 604800
findtime = 86400
maxretry = 3
EOF
    # SSH on another port (SSH_PORT=): the jail watches that one.
    if [ "${SSH_PORT:-22}" != 22 ]; then
        mkdir -p /etc/fail2ban/jail.d
        printf '%s\n' "# Written by Cipi (cipi ssh port): the jail watches the port SSH answers." "[sshd]" "port = ${SSH_PORT}" > /etc/fail2ban/jail.d/cipi-ssh-port.conf
        chmod 644 /etc/fail2ban/jail.d/cipi-ssh-port.conf
    fi

    systemctl restart fail2ban
    systemctl enable fail2ban

    ufw default deny incoming &>/dev/null
    ufw default allow outgoing &>/dev/null
    ufw allow "${SSH_PORT:-22}/tcp" &>/dev/null
    ufw allow 80/tcp &>/dev/null
    ufw allow 443/tcp &>/dev/null
    ufw --force enable &>/dev/null

    echo -e "${GREEN}✓ Firewall & fail2ban${NC}"
}

# ── DATABASE: MARIADB, OR NONE ────────────────────────────────

install_database() {
    if [[ "$DATABASE" == "none" ]]; then
        install_database_client
    else
        install_mariadb
    fi
}

# Where MariaDB's packages come from: MariaDB.org's repository when it has this
# release, the distribution's archive otherwise. MARIADB_SOURCE says which.
MARIADB_SOURCE=""
_mariadb_apt_source() {
    MARIADB_SOURCE="$(cipi_os_name) archive"
    _cipi_source_apt_helpers && cipi_sanitize_broken_apt_sources 2>/dev/null || _cipi_sanitize_known_broken_apt_sources
    if _cipi_source_apt_helpers && mariadb_setup_apt_repo; then
        MARIADB_SOURCE="MariaDB.org 11.4"
    else
        rm -f /etc/apt/sources.list.d/mariadb.list
    fi
}

# DATABASE=none: the state `cipi db uninstall mariadb --remove` leaves, from
# the first minute. The command-line client is there, as it is after that
# command: Laravel's schema:dump, `cipi aws database` and a dump of a database
# elsewhere need it.
install_database_client() {
    step_msg "No database server here: installing the client only..."

    _mariadb_apt_source
    _cipi_apt_update -qq
    _cipi_apt_install -y -qq mariadb-client

    # "Not installed" is written down, not left out: Cipi reads a server.json
    # that says nothing as one with MariaDB (db_ensure_engine_state in
    # lib/db.sh), and the monitor would then call it down every five minutes.
    # An engine that is already in the file (the installer run again) stays as
    # it is, with its password.
    mkdir -p /etc/cipi
    chmod 700 /etc/cipi
    [ -f /etc/cipi/server.json ] || echo '{}' > /etc/cipi/server.json
    local tmp
    tmp=$(mktemp)
    jq '
        .db_default_engine = (.db_default_engine // "mariadb")
        | .db_engines = ({mariadb: {installed: false, port: 3306}} + (.db_engines // {}))
    ' /etc/cipi/server.json > "$tmp"
    mv "$tmp" /etc/cipi/server.json
    chmod 600 /etc/cipi/server.json

    echo -e "${GREEN}✓ No database server on this machine — client only (${MARIADB_SOURCE})${NC}"
}

install_mariadb() {
    step_msg "Installing MariaDB..."

    _mariadb_apt_source
    _cipi_apt_update -qq
    _cipi_apt_install -y -qq mariadb-server mariadb-client

    # Generate root password
    local DB_ROOT_PASS
    DB_ROOT_PASS=$(openssl rand -base64 64 | tr -dc 'a-zA-Z0-9' | head -c 40)

    # Secure installation
    mysql <<SQL
ALTER USER 'root'@'localhost' IDENTIFIED BY '${DB_ROOT_PASS}';
CREATE USER IF NOT EXISTS 'root'@'127.0.0.1' IDENTIFIED BY '${DB_ROOT_PASS}';
GRANT ALL PRIVILEGES ON *.* TO 'root'@'127.0.0.1' WITH GRANT OPTION;
DELETE FROM mysql.user WHERE User='';
DELETE FROM mysql.user WHERE User='root' AND Host NOT IN ('localhost', '127.0.0.1', '::1');
DROP DATABASE IF EXISTS test;
DELETE FROM mysql.db WHERE Db='test' OR Db='test\\_%';
FLUSH PRIVILEGES;
SQL

    # Tune based on available RAM: the buffer pool, and connections for the
    # PHP-FPM pools a larger server may have. The same table as
    # db_server_sizing in lib/db.sh, which says why the lines from 8G and from
    # 200 on start an eighth under the round number.
    local RAM_MB
    RAM_MB=$(free -m | awk '/^Mem:/{print $2}')
    local BUFFER_POOL="256M" MAX_CONNECTIONS=100
    [ "$RAM_MB" -ge 2048 ] && BUFFER_POOL="512M"
    [ "$RAM_MB" -ge 4096 ] && BUFFER_POOL="1G"
    [ "$RAM_MB" -ge 8192 ] && BUFFER_POOL="2G"
    [ "$RAM_MB" -ge 16384 ] && BUFFER_POOL="4G"
    [ "$RAM_MB" -ge 28672 ] && BUFFER_POOL="8G"
    [ "$RAM_MB" -ge 57344 ] && BUFFER_POOL="16G"
    [ "$RAM_MB" -ge 114688 ] && BUFFER_POOL="32G"
    [ "$RAM_MB" -ge 7168 ] && MAX_CONNECTIONS=200
    [ "$RAM_MB" -ge 14336 ] && MAX_CONNECTIONS=300
    [ "$RAM_MB" -ge 28672 ] && MAX_CONNECTIONS=500
    [ "$RAM_MB" -ge 57344 ] && MAX_CONNECTIONS=1000

    cat > /etc/mysql/mariadb.conf.d/99-cipi.cnf <<CNFEOF
[mysqld]
bind-address = 127.0.0.1
innodb_buffer_pool_size = ${BUFFER_POOL}
innodb_log_file_size = 256M
innodb_flush_log_at_trx_commit = 2
innodb_flush_method = O_DIRECT
max_connections = ${MAX_CONNECTIONS}
character-set-server = utf8mb4
collation-server = utf8mb4_unicode_ci
skip-name-resolve
CNFEOF

    systemctl restart mariadb
    systemctl enable mariadb

    # Save config (merge with existing server.json to preserve root_password)
    mkdir -p /etc/cipi
    chmod 700 /etc/cipi
    [ -f /etc/cipi/server.json ] || echo '{}' > /etc/cipi/server.json
    local tmp
    tmp=$(mktemp)
    jq --arg p "$DB_ROOT_PASS" '
        . + {
            db_root_password: $p,
            db_default_engine: "mariadb",
            db_engines: ((.db_engines // {}) + {mariadb: {installed: true, port: 3306}})
        }
    ' /etc/cipi/server.json > "$tmp"
    mv "$tmp" /etc/cipi/server.json
    chmod 600 /etc/cipi/server.json

    echo -e "${GREEN}✓ MariaDB (${MARIADB_SOURCE}, buffer_pool: ${BUFFER_POOL})${NC}"
}

# ── VALKEY ──────────────────────────────────────────────────
# Valkey is a Redis-compatible (RESP, same config directives, port 6379) fork
# shipped in Ubuntu 24.04 Universe (`valkey` + `valkey-tools`). Apps keep using
# the phpredis extension and REDIS_* .env settings unchanged.

install_valkey() {
    step_msg "Installing Valkey..."

    _cipi_apt_install -y -qq valkey-server valkey-tools

    # Generate password
    local VALKEY_PASS
    VALKEY_PASS=$(openssl rand -base64 64 | tr -dc 'a-zA-Z0-9' | head -c 40)

    # Configure requirepass and bind to localhost
    if grep -q "^# *requirepass" /etc/valkey/valkey.conf; then
        sed -i "s/^# *requirepass.*/requirepass ${VALKEY_PASS}/" /etc/valkey/valkey.conf
    elif grep -q "^requirepass" /etc/valkey/valkey.conf; then
        sed -i "s/^requirepass.*/requirepass ${VALKEY_PASS}/" /etc/valkey/valkey.conf
    else
        echo "requirepass ${VALKEY_PASS}" >> /etc/valkey/valkey.conf
    fi

    # Ensure bind to localhost only
    if grep -q "^bind " /etc/valkey/valkey.conf; then
        sed -i "s/^bind .*/bind 127.0.0.1 -::1/" /etc/valkey/valkey.conf
    elif ! grep -q "^bind " /etc/valkey/valkey.conf; then
        echo "bind 127.0.0.1 -::1" >> /etc/valkey/valkey.conf
    fi

    systemctl restart valkey-server
    systemctl enable valkey-server

    # Save Valkey credentials in server.json (merge with existing)
    local tmp
    tmp=$(mktemp)
    jq --arg u "default" --arg p "$VALKEY_PASS" '. + {valkey_user: $u, valkey_password: $p}' /etc/cipi/server.json > "$tmp"
    mv "$tmp" /etc/cipi/server.json
    chmod 600 /etc/cipi/server.json

    echo -e "${GREEN}✓ Valkey $(valkey-server --version 2>/dev/null | awk '{print $3}' || echo "")${NC}"
}

# ── PHP (multi-version) ──────────────────────────────────────

# A new server gets PHP 8.6 (8.5 until Cipi 5.9.0) — a release of it, with
# every extension below. For its first days a new branch is in the
# repositories as a release candidate, and redis, memcached and imagick are
# separate projects that follow later: a server without phpredis has apps
# that cannot reach Valkey. Until apt has all of it the server gets
# PHP_FALLBACK, and the installer says so again at the end (the screen is
# cleared at every step). Servers already installed are not touched by any
# of this: there 8.6 is `cipi php install 8.6`, when the admin wants it.
readonly PHP_DEFAULT="8.6"
readonly PHP_FALLBACK="8.5"
readonly PHP_EXTENSIONS="fpm common cli curl bcmath mbstring mysql sqlite3 pgsql memcached redis zip xml soap gd imagick intl"
PHP_INSTALLED=""         # the version install_php installed
PHP_DEFAULT_SKIPPED=""   # why it is not PHP_DEFAULT, when it is not

# Why apt cannot give this server a complete release of PHP $1 right now.
# Prints nothing when it can.
_setup_php_unavailable() {
    local v="$1" cand e missing=""
    cand=$(apt-cache policy "php${v}-fpm" 2>/dev/null | awk '$1 == "Candidate:" { print $2 }' || true)
    if [[ -z "$cand" || "$cand" == "(none)" ]]; then
        echo "the repository has no PHP ${v} yet"
        return 0
    fi
    # 8.6.0~rc5-2+0~deb.sury.org.1+ubuntu24.04: "~" is how a Debian version
    # says "before the release".
    if [[ "$cand" =~ [0-9]~(alpha|beta|rc|RC|dev) ]]; then
        echo "the repository only has a pre-release of it (${cand%%-*})"
        return 0
    fi
    for e in $PHP_EXTENSIONS; do
        DEBIAN_FRONTEND=noninteractive apt-get install -s -qq "php${v}-${e}" >/dev/null 2>&1 || missing+=" ${e}"
    done
    [[ -z "$missing" ]] || echo "the repository has no php${v} package of:${missing}"
    return 0
}

install_php() {
    step_msg "Installing PHP..."

    _cipi_source_apt_helpers && cipi_sanitize_broken_apt_sources 2>/dev/null || _cipi_sanitize_known_broken_apt_sources
    if _cipi_source_apt_helpers; then
        if ! php_setup_apt_sources; then
            echo -e "${YELLOW}→ No multi-PHP repo for this $(cipi_os_name) release — using archive packages${NC}"
        fi
    elif [ "$CIPI_OS" = ubuntu ]; then
        add-apt-repository -y ppa:ondrej/php &>/dev/null
    fi
    _cipi_apt_update -qq

    PHP_INSTALLED="$PHP_DEFAULT"
    PHP_DEFAULT_SKIPPED=$(_setup_php_unavailable "$PHP_DEFAULT")
    if [[ -n "$PHP_DEFAULT_SKIPPED" ]]; then
        PHP_INSTALLED="$PHP_FALLBACK"
        echo -e "${YELLOW}→ PHP ${PHP_DEFAULT} is not ready for a new server (${PHP_DEFAULT_SKIPPED}) — installing PHP ${PHP_FALLBACK}${NC}"
    fi

    local VER="$PHP_INSTALLED"
    echo -e "${CYAN}→ PHP ${VER}...${NC}"

    local PACKAGES=""
    for EXT in $PHP_EXTENSIONS; do
        PACKAGES+=" php${VER}-${EXT}"
    done
    _cipi_apt_install -y -qq $PACKAGES

    # Cipi defaults. The last two lines are the PHP advisory mitigations of
    # 2026-10-21 (CVE-2026-109618/109619), the same lines every Cipi pool
    # carries (lib/common.sh php_fpm_ini_hardening): here they also cover
    # the stock `www` pool. PHP ignores fatal_error_backtraces before 8.5.
    cat > "/etc/php/${VER}/fpm/conf.d/99-cipi.ini" <<INIEOF
memory_limit = 256M
upload_max_filesize = 256M
post_max_size = 256M
max_execution_time = 300
max_input_time = 300
expose_php = Off
session.upload_progress.enabled = 0
fatal_error_backtraces = 0
INIEOF

    # Replace default www pool with a minimal placeholder so FPM can start.
    # No vhost points at it; it runs as www-data without open_basedir, so
    # its socket is 0600 — reachable by www-data alone, never by an app.
    cat > "/etc/php/${VER}/fpm/pool.d/www.conf" <<POOLEOF
[www]
user = www-data
group = www-data
listen = /run/php/php${VER}-fpm.sock
listen.owner = www-data
listen.group = www-data
listen.mode = 0600
pm = ondemand
pm.max_children = 2
pm.process_idle_timeout = 10s
POOLEOF

    systemctl restart "php${VER}-fpm"
    systemctl enable "php${VER}-fpm"

    # The server's PHP: the `php` command, the panel's pools, and what a new
    # app gets when no version is asked for. Set by hand, so that installing
    # another version later never moves it — `cipi php switch` does.
    update-alternatives --set php "/usr/bin/php${PHP_INSTALLED}" 2>/dev/null || true

    echo -e "${GREEN}✓ PHP ${PHP_INSTALLED}${NC}"
}

# ── COMPOSER ──────────────────────────────────────────────────

# 2.10.3 (2026-08-27) is a security release; the same floor as
# composer_security_floor in lib/common.sh.
readonly COMPOSER_MIN="2.10.3"

install_composer() {
    step_msg "Installing Composer..."

    curl -sS https://getcomposer.org/installer | php -- --install-dir=/usr/local/bin --filename=composer --quiet

    # The installer ships the current stable build, but guard the floor so
    # fresh installs never end up below the supported Composer release.
    local cv
    cv="$(composer --version --no-ansi 2>/dev/null | sed -n 's/.*Composer version \([0-9][0-9.]*\).*/\1/p' | head -1)"
    if [[ -z "$cv" ]] || [[ "$(printf '%s\n' "$COMPOSER_MIN" "$cv" | sort -V | head -1)" != "$COMPOSER_MIN" ]]; then
        composer self-update --2 --no-interaction 2>/dev/null || true
        cv="$(composer --version --no-ansi 2>/dev/null | sed -n 's/.*Composer version \([0-9][0-9.]*\).*/\1/p' | head -1)"
        if [[ -n "$cv" ]] && [[ "$(printf '%s\n' "$COMPOSER_MIN" "$cv" | sort -V | head -1)" != "$COMPOSER_MIN" ]]; then
            composer self-update "$COMPOSER_MIN" --no-interaction 2>/dev/null || true
        fi
    fi

    echo -e "${GREEN}✓ Composer$(composer --version 2>/dev/null | awk '{print " "$3}')${NC}"
}

# ── DEPLOYER ──────────────────────────────────────────────────

# Deployer comes from its GitHub release, pinned and checksummed
# (lib/deployer-install.sh). https://deployer.org/deployer.phar serves
# Deployer 6 now, and Cipi's recipes need 8: a server that got it could not
# deploy anything (#519). An install that does not get Deployer 8 stops here
# rather than finishing a server that cannot deploy.
install_deployer() {
    step_msg "Installing Deployer..."

    local helper="${CIPI_LIB}/deployer-install.sh" dl=""
    if [[ ! -f "$helper" ]]; then
        dl="/tmp/cipi-deployer-install-$$.sh"
        curl -fsSL "https://raw.githubusercontent.com/${REPO}/refs/heads/${BRANCH}/lib/deployer-install.sh" -o "$dl" 2>/dev/null || true
        helper="$dl"
    fi
    if [[ ! -s "$helper" ]]; then
        rm -f "$dl"
        echo -e "${RED}Error: could not load lib/deployer-install.sh${NC}"
        exit 1
    fi
    # shellcheck source=/dev/null
    source "$helper"
    [[ -n "$dl" ]] && rm -f "$dl"

    if ! cipi_deployer_install /usr/local/bin/dep; then
        echo -e "${RED}Error: Deployer ${CIPI_DEPLOYER_VERSION} could not be installed — without it no app can deploy.${NC}"
        exit 1
    fi

    echo -e "${GREEN}✓ Deployer $(cipi_deployer_phar_version /usr/local/bin/dep)${NC}"
}

# ── NODE.JS ───────────────────────────────────────────────────

install_nodejs() {
    step_msg "Installing Node.js..."

    # Node 22 LTS (20 reached end of life in April 2026). Per-app and server-wide
    # majors from nodejs.org are managed later with `cipi node`.
    curl -fsSL https://deb.nodesource.com/setup_22.x | bash - &>/dev/null
    _cipi_apt_install -y -qq nodejs

    echo -e "${GREEN}✓ Node.js $(node -v 2>/dev/null)${NC}"
}

# ── SUPERVISOR ────────────────────────────────────────────────

install_supervisor() {
    step_msg "Installing Supervisor..."

    _cipi_apt_install -y -qq supervisor

    # Every program Supervisor runs inherits its file-descriptor limit, and a
    # WebSocket server spends one descriptor per connected client — systemd's
    # default of 1024 would stop Reverb at around a thousand. A drop-in rather
    # than supervisord's own `minfds`, which makes supervisord refuse to start
    # when the limit cannot be reached and would take every queue worker on the
    # box down with it. Written before the first start, so it applies at once.
    mkdir -p /etc/systemd/system/supervisor.service.d
    cat > /etc/systemd/system/supervisor.service.d/cipi-nofile.conf <<'SUPEOF'
# Managed by Cipi — file-descriptor headroom for long-lived connections.
# One descriptor per open WebSocket; supervisord's children inherit this.
[Service]
LimitNOFILE=65535
SUPEOF
    systemctl daemon-reload

    systemctl enable supervisor
    systemctl start supervisor

    echo -e "${GREEN}✓ Supervisor${NC}"
}

# ── LET'S ENCRYPT ─────────────────────────────────────────────

install_certbot() {
    step_msg "Installing Certbot..."

    _cipi_apt_install -y -qq certbot python3-certbot-nginx

    # certbot only issues and renews; Cipi writes the HTTPS vhost itself. A
    # renewed certificate is served once nginx reloads, and certbot runs this
    # hook after every renewal — certbot.timer and the weekly cron alike.
    mkdir -p /etc/letsencrypt/renewal-hooks/deploy
    cat > /etc/letsencrypt/renewal-hooks/deploy/cipi-reload-nginx <<'HOOKEOF'
#!/bin/sh
# Managed by Cipi — certbot runs this after every renewed certificate, so that
# nginx serves it. A failing config test is reported by certbot, not hidden.
nginx -t -q && exec systemctl reload nginx
HOOKEOF
    chmod 755 /etc/letsencrypt/renewal-hooks/deploy/cipi-reload-nginx

    echo -e "${GREEN}✓ Certbot${NC}"
}

# ── CIPI CLI ──────────────────────────────────────────────────

install_cipi() {
    step_msg "Installing Cipi CLI..."

    mkdir -p /opt/cipi/{lib,templates}
    mkdir -p /etc/cipi
    mkdir -p /var/log/cipi
    chmod 700 /etc/cipi

    cd /tmp
    rm -rf cipi-install
    GIT_TERMINAL_PROMPT=0 git clone -b "$BRANCH" --depth 1 "https://github.com/${REPO}.git" cipi-install 2>/dev/null

    BUILD="$(tr -d '[:space:]' < /tmp/cipi-install/version.md 2>/dev/null)"
    [[ -z "$BUILD" ]] && { echo "Cannot read version.md from repo"; exit 1; }

    # Main CLI
    cp cipi-install/cipi /usr/local/bin/cipi
    chmod 700 /usr/local/bin/cipi

    # Lib scripts
    cp cipi-install/lib/*.sh /opt/cipi/lib/
    # The keys a release may be signed with: trusted only once someone turns
    # the check on and compares their fingerprint (cipi self-update policy).
    [[ -f cipi-install/release-signers ]] && install -m 644 cipi-install/release-signers /opt/cipi/release-signers
    chmod 755 /opt/cipi /opt/cipi/lib
    chmod 700 /opt/cipi/lib/*.sh
    # cipi-app-post-deploy runs as the app user and sources yml.sh for the
    # deploy.post steps of cipi.yml: it has to be readable by every app user.
    chmod 644 /opt/cipi/lib/yml.sh
    cp cipi-install/lib/gui-reset-admin.php /opt/cipi/lib/ 2>/dev/null || true
    cp cipi-install/lib/cipi-webhook.php /opt/cipi/lib/ 2>/dev/null || true
    chmod 644 /opt/cipi/lib/gui-reset-admin.php 2>/dev/null || true
    # The Python helpers of lib/serverless.sh (cipi serverless), run by root
    # with python3 -I: root's, readable by root alone.
    for f in cipi-serverless.py cipi-lambda-proxy.py; do
        [[ -f "cipi-install/lib/${f}" ]] && install -o root -g root -m 600 "cipi-install/lib/${f}" "/opt/cipi/lib/${f}"
    done
    # …and of the balancer, traffic, the Optimizer, analytics, the Security Scanner and the slow query log.
    for f in cipi-balancer.py cipi-traffic.py cipi-optimizer.py cipi-analytics.py cipi-secscan.py cipi-slowlog.py cipi-mailer.py; do
        [[ -f "cipi-install/lib/${f}" ]] && install -o root -g root -m 600 "cipi-install/lib/${f}" "/opt/cipi/lib/${f}"
    done

    # Deployer templates (per app type: laravel, custom)
    if [ -d "cipi-install/lib/deployer" ]; then
        cp -r cipi-install/lib/deployer /opt/cipi/lib/
    fi
    # The WAF's source: `cipi waf install` builds the engine from it.
    if [ -d "cipi-install/lib/optimizer" ]; then
        rm -rf /opt/cipi/lib/optimizer
        cp -r cipi-install/lib/optimizer /opt/cipi/lib/
        chown -R root:root /opt/cipi/lib/optimizer
        chmod 755 /opt/cipi/lib/optimizer && chmod 644 /opt/cipi/lib/optimizer/*.js
    fi
    if [ -d "cipi-install/lib/waf" ]; then
        rm -rf /opt/cipi/lib/waf
        cp -r cipi-install/lib/waf /opt/cipi/lib/
        chown -R root:root /opt/cipi/lib/waf
        chmod -R go-w /opt/cipi/lib/waf
    fi

    # The panel's API and GUI are not here: `cipi api` and `cipi gui` install
    # their latest release (Packagist; the tags of github.com/cipi-sh/gui).

    # Worker helper
    cp cipi-install/lib/cipi-worker.sh /usr/local/bin/cipi-worker
    chmod 700 /usr/local/bin/cipi-worker

    # FrankenPHP link for Octane releases (Deployer, as the app user)
    cp cipi-install/lib/cipi-frankenphp-link.sh /usr/local/bin/cipi-frankenphp-link
    chmod 755 /usr/local/bin/cipi-frankenphp-link
    install -d -m 755 /opt/cipi-frankenphp /opt/cipi-frankenphp/builds /opt/cipi-frankenphp/apps

    # The app user's way to empty its own nginx page cache (cipi cache), by sudo
    cp cipi-install/lib/cipi-cache-clear.sh /usr/local/bin/cipi-cache-clear
    chmod 755 /usr/local/bin/cipi-cache-clear
    # …and to change what that cache keeps out, where root allows it (app-rules)
    cp cipi-install/lib/cipi-cache-rules.sh /usr/local/bin/cipi-cache-rules
    chmod 755 /usr/local/bin/cipi-cache-rules

    # Cron notification wrapper
    cp cipi-install/lib/cipi-cron-notify.sh /usr/local/bin/cipi-cron-notify
    chmod 700 /usr/local/bin/cipi-cron-notify

    # PAM auth notification script
    cp cipi-install/lib/cipi-auth-notify.sh /usr/local/bin/cipi-auth-notify
    chmod 700 /usr/local/bin/cipi-auth-notify

    # App-level failure notification (called by app users via sudo)
    cp cipi-install/lib/cipi-app-notify.sh /usr/local/bin/cipi-app-notify
    chmod 700 /usr/local/bin/cipi-app-notify

    # Automatic (webhook) deploy wrapper — runs as the app user from its crontab
    cp cipi-install/lib/cipi-app-deploy.sh /usr/local/bin/cipi-app-deploy
    chmod 755 /usr/local/bin/cipi-app-deploy
    cp cipi-install/lib/cipi-app-post-deploy.sh /usr/local/bin/cipi-app-post-deploy
    chmod 755 /usr/local/bin/cipi-app-post-deploy
    # Deploy audit ledger writer — called (root, via per-app sudoers) by every
    # app's Deployer recipe, whatever started the deploy
    cp cipi-install/lib/cipi-deploy-audit.sh /usr/local/bin/cipi-deploy-audit
    chmod 700 /usr/local/bin/cipi-deploy-audit
    # Log seal — the rotated logs in a hash chain, every night (cron below)
    cp cipi-install/lib/cipi-log-seal.sh /usr/local/bin/cipi-log-seal
    chmod 700 /usr/local/bin/cipi-log-seal
    # Node frontend apps: blue/green switch (root), process launcher (app user),
    # webhook receiver for apps without cipi/agent
    cp cipi-install/lib/cipi-node-switch.sh /usr/local/bin/cipi-node-switch
    chmod 700 /usr/local/bin/cipi-node-switch
    cp cipi-install/lib/cipi-node-run.sh /usr/local/bin/cipi-node-run
    chmod 755 /usr/local/bin/cipi-node-run
    # Laravel Rust: the toolchain a repository pins, installed for its deploy (root)
    cp cipi-install/lib/cipi-rust-toolchain.sh /usr/local/bin/cipi-rust-toolchain
    chmod 700 /usr/local/bin/cipi-rust-toolchain
    install -d -m 755 /usr/local/share/cipi
    install -m 644 cipi-install/lib/cipi-webhook.php /usr/local/share/cipi/webhook.php
    # Laravel Go: what makes an app's Inertia SSR server listen on the app's
    # own port (loaded by Node, as the app user)
    install -m 644 cipi-install/lib/cipi-ssr-port.cjs /usr/local/share/cipi/ssr-port.cjs
    # What a PHP-FPM's OPcache holds (cipi php opcache): PHP-FPM reads it, root owns it.
    install -m 644 cipi-install/lib/cipi-opcache-probe.php /usr/local/share/cipi/opcache-probe.php
    # OPcache sized to this server's RAM for the PHP installed above, and given
    # to a pool only when its user may read the file (lib/opcache.sh).
    if [ -n "${PHP_INSTALLED:-}" ]; then
        if ( CIPI_LIB=/opt/cipi/lib; . /opt/cipi/lib/opcache.sh && opcache_defaults_write "$PHP_INSTALLED" >/dev/null ); then
            systemctl restart "php${PHP_INSTALLED}-fpm" 2>/dev/null || true
        fi
    fi

    cp cipi-install/lib/cipi-read-app-logs.sh /usr/local/bin/cipi-read-app-logs
    chmod 755 /usr/local/bin/cipi-read-app-logs
    # sshd runs it as the cipi user and refuses a command anyone else can write.
    cp cipi-install/lib/cipi-ssh-keys.sh /usr/local/bin/cipi-ssh-keys
    chown root:root /usr/local/bin/cipi-ssh-keys
    chmod 755 /usr/local/bin/cipi-ssh-keys

    # HTTP healthcheck cron helper
    cp cipi-install/lib/cipi-health-check.sh /usr/local/bin/cipi-health-check
    chmod 700 /usr/local/bin/cipi-health-check
    cp cipi-install/lib/cipi-scan-manifest.sh /usr/local/bin/cipi-scan-manifest
    chmod 755 /usr/local/bin/cipi-scan-manifest
    # Integrity baselines live outside /home/<app>, root-only: the app user must
    # not be able to rewrite the manifest it is checked against.
    install -d -m 700 -o root -g root /var/lib/cipi/manifests
    # Deploy audit ledger starts now: `cipi compliance` expects every release
    # published after this moment to have a ledger record.
    date -u '+%Y-%m-%dT%H:%M:%SZ' > /var/lib/cipi/deploy-audit-since
    chmod 600 /var/lib/cipi/deploy-audit-since
    cp cipi-install/lib/cipi-crowdsec-rescue.py /usr/local/bin/cipi-crowdsec-rescue
    chmod 700 /usr/local/bin/cipi-crowdsec-rescue
    cp cipi-install/lib/cipi-crowdsec-rescue-hole.sh /usr/local/bin/cipi-crowdsec-rescue-hole
    chmod 700 /usr/local/bin/cipi-crowdsec-rescue-hole
    mkdir -p /var/log/cipi/health
    if [ ! -f /etc/cron.d/cipi-health ]; then
        cat > /etc/cron.d/cipi-health <<'EOF'
# Cipi app HTTP healthchecks (every 5 minutes)
*/5 * * * * root /usr/local/bin/cipi-health-check >/dev/null 2>&1
EOF
        chmod 644 /etc/cron.d/cipi-health
    fi

    # System monitor (disk, SSL expiry, services, workers, 5xx, fs, load).
    # On by default like the healthchecks; `cipi monitor disable <check>` opts out.
    cp cipi-install/lib/cipi-monitor.sh /usr/local/bin/cipi-monitor
    chmod 755 /usr/local/bin/cipi-monitor
    mkdir -p /var/log/cipi/monitor
    if [ ! -f /etc/cron.d/cipi-monitor ]; then
        cat > /etc/cron.d/cipi-monitor <<'EOF'
# Cipi system monitor (every 5 minutes)
*/5 * * * * root /usr/local/bin/cipi-monitor >/dev/null 2>&1
EOF
        chmod 644 /etc/cron.d/cipi-monitor
    fi

    # Metrics & health history (5.11.0): every minute, SQLite, nothing listening.
    # `cipi metrics disable` stops it; the retention is `cipi metrics retention`.
    cp cipi-install/lib/cipi-metrics.sh /usr/local/bin/cipi-metrics
    chmod 755 /usr/local/bin/cipi-metrics
    install -d -m 750 -o root -g www-data /var/lib/cipi-metrics
    if [ ! -f /etc/cron.d/cipi-metrics ]; then
        cat > /etc/cron.d/cipi-metrics <<'EOF'
# Cipi metrics & health history (every minute) — cipi metrics
* * * * * root /usr/local/bin/cipi-metrics >/dev/null 2>&1
EOF
        chmod 644 /etc/cron.d/cipi-metrics
    fi

    # Templates (if any)
    cp cipi-install/templates/* /opt/cipi/templates/ 2>/dev/null || true

    chown -R root:root /usr/local/bin/cipi /usr/local/bin/cipi-worker /usr/local/bin/cipi-cron-notify /usr/local/bin/cipi-auth-notify /usr/local/bin/cipi-app-notify /usr/local/bin/cipi-app-deploy /usr/local/bin/cipi-app-post-deploy /usr/local/bin/cipi-deploy-audit /usr/local/bin/cipi-log-seal /usr/local/bin/cipi-node-switch /usr/local/bin/cipi-node-run /usr/local/bin/cipi-rust-toolchain /usr/local/bin/cipi-read-app-logs /usr/local/bin/cipi-health-check /usr/local/bin/cipi-monitor /usr/local/bin/cipi-metrics /usr/local/bin/cipi-scan-manifest /usr/local/bin/cipi-crowdsec-rescue /usr/local/bin/cipi-crowdsec-rescue-hole /usr/local/bin/cipi-frankenphp-link /usr/local/bin/cipi-cache-clear /usr/local/bin/cipi-cache-rules /opt/cipi /opt/cipi-frankenphp

    # Shell tab-completion — installed for every shell, no activation needed:
    # /etc/bash_completion.d/cipi, the zsh vendor file, and an /etc/profile.d
    # loader that works even without the bash-completion package.
    if [ -f /opt/cipi/lib/completion.sh ]; then
        # shellcheck source=/dev/null
        . /opt/cipi/lib/completion.sh
        _completion_install_system || true
    fi

    # Generate vault key for config encryption
    if [ ! -f /etc/cipi/.vault_key ]; then
        openssl rand -base64 32 > /etc/cipi/.vault_key
        chmod 400 /etc/cipi/.vault_key
    fi

    # Source vault functions now that lib is installed
    source "${CIPI_LIB}/vault.sh"

    # Init config files (encrypted)
    for f in apps.json databases.json; do
        if [ ! -f "/etc/cipi/$f" ]; then
            echo "{}" | vault_write "$f"
        fi
    done

    # Seal any config files written in plaintext earlier in setup
    for f in server.json; do
        [ -f "/etc/cipi/$f" ] && vault_seal "$f"
    done

    # Version — not a secret: the panel's API reads it to know what this server
    # can do, whatever the umask setup ran with (#651).
    echo "$BUILD" > /etc/cipi/version
    chmod 644 /etc/cipi/version

    # Sudoers for the panel (www-data runs cipi via sudo — restricted to API
    # commands only). Written only when the API or the GUI is installed, so a
    # fresh server has no www-data → root path at all; `cipi api <domain>` and
    # `cipi gui <domain>` write it when they install (5.9.0).
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/cipi-api-sudoers.sh"
    ensure_cipi_api_sudoers

    rm -rf /tmp/cipi-install

    echo -e "${GREEN}✓ Cipi CLI v${BUILD}${NC}"
}

# ── PAM AUTH NOTIFICATIONS ────────────────────────────────────

setup_pam() {
    # Restrict su to sudo group members only (blocks app users from su to root/cipi)
    if ! grep -q '^auth\s\+required\s\+pam_wheel\.so' /etc/pam.d/su 2>/dev/null; then
        sed -i '/^#.*pam_wheel\.so/c\auth       required   pam_wheel.so group=sudo' /etc/pam.d/su \
            || echo 'auth       required   pam_wheel.so group=sudo' >> /etc/pam.d/su
    fi
    echo -e "${GREEN}✓ su restricted to sudo group${NC}"

    if [[ -x /usr/local/bin/cipi-auth-notify ]]; then
        if ! grep -q 'cipi-auth-notify' /etc/pam.d/sudo 2>/dev/null; then
            echo 'session optional pam_exec.so seteuid /usr/local/bin/cipi-auth-notify' >> /etc/pam.d/sudo
        fi
        if ! grep -q 'cipi-auth-notify' /etc/pam.d/sshd 2>/dev/null; then
            echo 'session optional pam_exec.so seteuid /usr/local/bin/cipi-auth-notify' >> /etc/pam.d/sshd
        fi
        if ! grep -q 'cipi-auth-notify' /etc/pam.d/su 2>/dev/null; then
            echo 'session optional pam_exec.so seteuid /usr/local/bin/cipi-auth-notify' >> /etc/pam.d/su
        fi
        echo -e "${GREEN}✓ PAM auth notifications${NC}"
    fi
}

# ── CRON JOBS ─────────────────────────────────────────────────

setup_cron() {
    step_msg "Setting up cron jobs..."

    mkdir -p /var/log/cipi

    # Configure unattended-upgrades: security patches only.
    # nginx / mariadb / postgresql / valkey / php stay off the automatic path
    # (a database restart is not a 4am surprise). PHP has a daily cron
    # (`cipi php upgrade`); the others wait for `cipi nginx upgrade`,
    # `cipi db upgrade`, `cipi service upgrade valkey`.
    cat > /etc/apt/apt.conf.d/50cipi-unattended-upgrades <<'UUEOF'
Unattended-Upgrade::Allowed-Origins {
    "${distro_id}:${distro_codename}-security";
    "${distro_id}ESMApps:${distro_codename}-apps-security";
    "${distro_id}ESM:${distro_codename}-infra-security";
};
Unattended-Upgrade::Package-Blacklist {
    "nginx";
    "nginx-core";
    "nginx-full";
    "nginx-extras";
    "mariadb-server";
    "mariadb-client";
    "mariadb-common";
    "postgresql";
    "postgresql-.*";
    "postgresql-common";
    "postgresql-client.*";
    "valkey";
    "valkey-server";
    "php.*";
    "libphp.*";
};
Unattended-Upgrade::AutoFixInterruptedDpkg "true";
Unattended-Upgrade::MinimalSteps "true";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
Unattended-Upgrade::Automatic-Reboot "false";
Dpkg::Options {
    "--force-confdef";
    "--force-confold";
};
UUEOF
    # Debian's security archive is named another way (suite stable-security,
    # codename trixie-security): none of the lines above would match it.
    if [ "$CIPI_OS" = debian ]; then
        cat >> /etc/apt/apt.conf.d/50cipi-unattended-upgrades <<'UUEOF'
Unattended-Upgrade::Origins-Pattern {
    "origin=Debian,codename=${distro_codename}-security,label=Debian-Security";
};
UUEOF
    fi

    # Enable periodic security updates
    cat > /etc/apt/apt.conf.d/20cipi-auto-upgrades <<'AUEOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
AUEOF

    # No daily drop of the page cache and flush of the swap (until 5.28.0, at
    # 05:50): the kernel gives cached memory back as soon as something needs
    # it, and dropping it made nginx, PHP-FPM, MariaDB and Valkey read their
    # files from disk again every morning; what is in swap comes back when used.
    (crontab -l 2>/dev/null | grep -v "CIPI" || true; cat <<'CRONEOF'
# === CIPI CRON JOBS ===
# Cipi self-update (daily 3:50 AM)
50 3 * * * /usr/local/bin/cipi-cron-notify self-update /usr/local/bin/cipi self-update >> /var/log/cipi/cipi.log 2>&1
# PHP security patch check (daily 3:30 AM)
30 3 * * * /usr/local/bin/cipi-cron-notify php-upgrade /usr/local/bin/cipi php upgrade >> /var/log/cipi/php-upgrade.log 2>&1
# SSL renewal (Sunday 4 AM) — no --nginx: each certificate renews the way it
# was issued (HTTP-01 via nginx, DNS-01 via Cloudflare for wildcards)
10 4 * * 0 /usr/local/bin/cipi-cron-notify ssl-renew certbot renew --non-interactive --post-hook "systemctl reload nginx" >> /var/log/cipi/certbot.log 2>&1
# Security updates — unattended-upgrades handles this daily via APT::Periodic
# Stack patches (nginx / MariaDB / PostgreSQL / Valkey / Node.js / Composer):
#   every night at 04:20 — /etc/cron.d/cipi-autoupdate (cipi autoupdate)
# What is waiting (a reboot, a patch, a warning): every morning at 07:30 —
#   /etc/cron.d/cipi-pending (cipi pending)
# Weekly apt cache cleanup (Sunday 5 AM)
0 5 * * 0 apt-get clean && apt-get autoclean >> /var/log/cipi/updates.log 2>&1
CRONEOF
    ) | crontab -

    # The two jobs above live in /etc/cron.d, the same files lib/autoupdate.sh
    # and lib/pending.sh write (autoupdate_cron_write, pending_cron_write).
    cat > /etc/cron.d/cipi-autoupdate <<'EOF'
# Cipi — nightly patch updates of nginx, MariaDB, PostgreSQL, Valkey, Node.js,
# Composer, FrankenPHP, CrowdSec, cloudflared, Tailscale and NetBird
# (cipi autoupdate). Per component: cipi autoupdate off <name>.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
20 4 * * * root /usr/local/bin/cipi-cron-notify autoupdate /usr/local/bin/cipi autoupdate run >> /var/log/cipi/autoupdate.log 2>&1
EOF
    chmod 644 /etc/cron.d/cipi-autoupdate
    cat > /etc/cron.d/cipi-pending <<'EOF'
# Cipi — daily look at what is waiting: a reboot, a patch, a warning
# (cipi pending). Mails the list when it changes; off: cipi notifications.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
30 7 * * * root /usr/local/bin/cipi pending --cron >> /var/log/cipi/pending.log 2>&1
EOF
    chmod 644 /etc/cron.d/cipi-pending

    # ── GDPR-compliant log rotation ──

    # Application logs (Laravel, PHP-FPM, workers, deploy) — 12 months
    # What root writes for an app (nginx, supervisor workers, deploy.log) is in
    # /var/log/cipi-apps/<app>, not in ~/logs: see app_log_dir in lib/common.sh.
    install -d -m 755 -o root -g root /var/log/cipi-apps
    # What an app writes itself in its own home (Laravel's logs, the PHP-FPM
    # error log) is not here: each app has its own rule, cipi-home-<app>,
    # which logrotate runs as the app user — app_logrotate_rule in
    # lib/common.sh, written when the app is created.
    cat > /etc/logrotate.d/cipi-app-logs <<'EOF'
/var/log/cipi-apps/*/worker-*.log
/var/log/cipi-apps/*/deploy.log
/var/log/cipi-queue.log {
    su root adm
    daily
    missingok
    rotate 365
    compress
    delaycompress
    notifempty
    copytruncate
}
EOF

    # HTTP / Navigation logs (nginx access & error) — 90 days
    cat > /etc/logrotate.d/cipi-http-logs <<'EOF'
/var/log/cipi-apps/*/nginx-access.log
/var/log/cipi-apps/*/nginx-error.log
/var/log/nginx/*.log {
    daily
    missingok
    rotate 90
    compress
    delaycompress
    notifempty
    sharedscripts
    copytruncate
    postrotate
        [ -f /var/run/nginx.pid ] && kill -USR1 $(cat /var/run/nginx.pid) 2>/dev/null || true
    endscript
}
EOF

    # Security logs (firewall, fail2ban, auth) — 12 months
    # "su root adm" in every block that names a log directly in /var/log:
    # that directory is root:syslog 0775 where rsyslog is installed, and
    # logrotate skips a log in a directory a group other than root can write
    # unless the rule says who to rotate as. Ubuntu's /etc/logrotate.conf says
    # the same for the rules it includes; with the line here a rule read on
    # its own (logrotate -d /etc/logrotate.d/cipi-*, cipi pending) agrees with
    # the nightly run. See logrotate_cipi_su in lib/common.sh.
    cat > /etc/logrotate.d/cipi-security-logs <<'EOF'
/var/log/fail2ban.log {
    su root adm
    daily
    missingok
    rotate 365
    compress
    delaycompress
    notifempty
    create 0640 root adm
    postrotate
        fail2ban-client flushlogs >/dev/null 2>&1 || true
    endscript
}
/var/log/ufw.log {
    su root adm
    daily
    missingok
    rotate 365
    compress
    delaycompress
    notifempty
    create 0640 syslog adm
    postrotate
        /usr/lib/rsyslog/rsyslog-rotate 2>/dev/null || invoke-rc.d rsyslog rotate >/dev/null 2>&1 || true
    endscript
}
/var/log/auth.log {
    su root adm
    daily
    missingok
    rotate 365
    compress
    delaycompress
    notifempty
    create 0640 syslog adm
    postrotate
        /usr/lib/rsyslog/rsyslog-rotate 2>/dev/null || invoke-rc.d rsyslog rotate >/dev/null 2>&1 || true
    endscript
}
EOF

    # Ubuntu's rsyslog writes as syslog; Debian's as root, and has no such user:
    # logrotate would skip both logs.
    id syslog >/dev/null 2>&1 || sed -i 's/^    create 0640 syslog adm$/    create 0640 root adm/' /etc/logrotate.d/cipi-security-logs

    # Remove conflicting system logrotate configs
    rm -f /etc/logrotate.d/cipi-apps
    rm -f /etc/logrotate.d/nginx
    rm -f /etc/logrotate.d/fail2ban
    # auth.log and ufw.log are in Ubuntu's rules for rsyslog and ufw too:
    # logrotate refuses a log named twice and every run ends in an error
    # (#640). They are taken out of those rules (logrotate_distro_dedupe).
    if [[ -f "${CIPI_LIB}/common.sh" ]]; then
        # shellcheck source=/dev/null
        ( source "${CIPI_LIB}/common.sh" && logrotate_distro_dedupe >/dev/null ) 2>/dev/null || true
    fi

    # The audit trail (5.29.0): /var/log/cipi rotated on its own and kept like
    # the security logs (cipi-admin-logs); a root copy of the panel API's
    # records and of every deploy (rsyslog → /var/log/cipi/audit.log); the
    # rotated logs sealed every night (cipi-log-seal, cipi compliance seal).
    if [[ -f "${CIPI_LIB}/log-audit.sh" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/log-audit.sh"
        cipi_admin_logs_rule_write 365 >/dev/null || true
        if [[ "$(cipi_audit_rsyslog_write 2>/dev/null || true)" == changed ]]; then
            systemctl restart rsyslog 2>/dev/null || true
        fi
        cipi_log_seal_cron_write || true
    fi

    echo -e "${GREEN}✓ Cron jobs & GDPR log rotation${NC}"
}

# ── FINAL ─────────────────────────────────────────────────────

# The credentials once, in one layout (a title, then User: and Password:
# under it), and nothing else on the screen until they are saved — a field
# user lost the "save these" line under a page of optional commands. The
# optional layers come after, as questions.
final_summary() {
    clear

    [[ -n "$SERVER_IP" ]] || detect_server_ip
    source "${CIPI_LIB}/vault.sh"
    source "${CIPI_LIB}/credentials.sh"
    CRED_SERVER_IP="$SERVER_IP"

    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  ${GREEN}${BOLD}CIPI v${BUILD} INSTALLED SUCCESSFULLY${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo -e "  ${YELLOW}${BOLD}⚠ SAVE THESE CREDENTIALS NOW${NC}"
    echo -e "  ${DIM}Shown once here. Again later, logged in as cipi: sudo cipi credentials${NC}"
    echo -e "  ${DIM}As CSV for your password manager: sudo cipi credentials export${NC}"
    echo ""
    credentials_card
    source "${CIPI_LIB}/link.sh"
    link_offer server
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    _confirm_credentials_saved
    echo ""
    echo -e "  ${BOLD}Getting started${NC}"
    if [[ "$SSH_HARDENING" == "low" && ${#SSH_PUBKEYS[@]} -eq 0 ]]; then
        echo -e "  Log in:         ${CYAN}as you do now${NC} ${DIM}— the cipi user has no key yet: cipi ssh add${NC}"
    else
        echo -e "  Log in:         ${CYAN}ssh$([ "${SSH_PORT:-22}" != 22 ] && echo " -p ${SSH_PORT}") cipi@${SERVER_IP:-<server-ip>}${NC}"
    fi
    if [[ "$SSH_HARDENING" == "low" ]]; then
        echo -e "  SSH hardening:  ${YELLOW}low${NC} ${DIM}— root and passwords as this server had them. Raise: cipi ssh hardening high${NC}"
    fi
    if [[ "$SERVER_IP_KIND" == "internal" ]]; then
        echo -e "  ${DIM}${SERVER_IP} is this server's address on its private network (no public one was found).${NC}"
        echo -e "  ${DIM}If it is reached at another one — a load balancer, a NAT — say it: cipi server ip <address>${NC}"
    fi
    echo -e "  Server status:  ${CYAN}cipi status${NC}"
    if [[ "$DATABASE" == "none" ]]; then
        echo -e "  Database:       ${YELLOW}none on this server${NC} ${DIM}— write yours in the DB_* lines of each app's .env: cipi app env <app>${NC}"
    fi
    echo -e "  Create an app:  ${CYAN}cipi app create${NC}"
    echo -e "  All commands:   ${CYAN}cipi help${NC}"
    echo -e "  ${DIM}Server sync key (cipi sync push): /home/cipi/.ssh/id_ed25519.pub${NC}"
    echo ""
    if [[ -n "$PHP_DEFAULT_SKIPPED" ]]; then
        echo -e "  ${YELLOW}${BOLD}PHP ${PHP_INSTALLED}, not ${PHP_DEFAULT}${NC} — ${PHP_DEFAULT_SKIPPED}."
        echo -e "  When it has:    ${CYAN}cipi php install ${PHP_DEFAULT}${NC}, then ${CYAN}cipi php switch ${PHP_DEFAULT}${NC} to make it the server's PHP"
        echo ""
    fi
    _setup_optional_wizard
}

# Nothing goes on until the credentials are saved: y, or the question again.
_confirm_credentials_saved() {
    if ! _has_tty; then
        echo -e "  ${DIM}No terminal — not asking. They are in /etc/cipi (encrypted): sudo cipi credentials${NC}"
        return 0
    fi
    local a
    while true; do
        echo -en "  ${BOLD}Have you saved these credentials in a password manager?${NC} [y/N] "
        read -r a < /dev/tty
        [[ "$a" =~ ^[Yy]$ ]] && break
        echo -e "  ${YELLOW}Please save them first — copy them into your password manager, then type y.${NC}"
    done
    echo -e "  ${GREEN}✓ Credentials saved${NC}"
}

# The optional layers, one yes/no each, instead of a page of commands under
# the credentials. Each runs the normal command with stdin on the terminal:
# this script's own stdin is the pipe from wget.
# Optional: the token of the Git provider. With one, `cipi app create` adds
# the deploy key and the webhook to the repository by itself; without one
# both are added by hand, for every app — and that was only said afterwards.
# The token is read without echo and handed to `cipi git <provider>-token`,
# the command that saves it later too. Nothing is asked without a terminal.
_setup_git_token() {
    local choice provider label token url
    echo -e "  ${BOLD}Optional — your Git provider${NC}"
    echo -e "  ${DIM}With an access token, ${NC}cipi app create${DIM} adds the deploy key and the push webhook to each${NC}"
    echo -e "  ${DIM}repository by itself. Without one you add both by hand for every app. It can be added later.${NC}"
    echo ""
    _has_tty || { echo -e "  ${DIM}Later: cipi git github-token <token>  (gitlab-token, bitbucket-token, azure-token, hub-token — cipi help git)${NC}"; echo ""; return 0; }
    echo -e "    ${CYAN}1${NC}  GitHub"
    echo -e "    ${CYAN}2${NC}  GitLab ${DIM}(gitlab.com or self-hosted)${NC}"
    echo -e "    ${CYAN}3${NC}  Bitbucket"
    echo -e "    ${CYAN}4${NC}  Azure DevOps"
    echo -e "    ${CYAN}5${NC}  Hub ${DIM}(self-hosted: hub.web.ap.it)${NC}"
    echo -e "    ${CYAN}Enter${NC}  skip — I will add it later, or add keys and webhooks by hand"
    echo -en "  ${BOLD}Where are your repositories?${NC} [1-5, Enter = skip] "
    read -r choice < /dev/tty
    case "$(printf '%s' "$choice" | tr -d '[:space:]')" in
        1) provider=github; label="GitHub" ;;
        2) provider=gitlab; label="GitLab" ;;
        3) provider=bitbucket; label="Bitbucket" ;;
        4) provider=azure; label="Azure DevOps" ;;
        5) provider=hub; label="Hub" ;;
        *) echo -e "  ${DIM}Skipped. Later: cipi git github-token <token>  (cipi help git for the other providers)${NC}"; echo ""; return 0 ;;
    esac
    echo ""
    echo -e "  ${BOLD}How to create the token${NC}"
    case "$provider" in
        github)
            echo -e "  ${CYAN}https://github.com/settings/personal-access-tokens/new${NC}  ${DIM}(Settings → Developer settings → Fine-grained tokens)${NC}"
            echo -e "    Repository access   the repositories you will deploy (or all)"
            echo -e "    Permissions         ${BOLD}Administration: Read and write${NC}  ${DIM}(deploy keys)${NC}"
            echo -e "                        ${BOLD}Webhooks: Read and write${NC}"
            echo -e "  ${DIM}A classic token works too: scopes ${NC}repo${DIM} and ${NC}admin:repo_hook${DIM}.${NC}"
            ;;
        gitlab)
            echo -e "  ${CYAN}https://gitlab.com/-/user_settings/personal_access_tokens${NC}  ${DIM}(or the same page of your own GitLab)${NC}"
            echo -e "    Scope               ${BOLD}api${NC}"
            echo -e "    Role                ${BOLD}Maintainer${NC} on the projects you will deploy"
            echo -en "  ${BOLD}Self-hosted GitLab URL${NC} ${DIM}(Enter = gitlab.com)${NC}: "
            read -r url < /dev/tty
            url=$(printf '%s' "$url" | tr -d '[:space:]')
            if [[ -n "$url" ]]; then
                /usr/local/bin/cipi git gitlab-url "$url" < /dev/tty || echo -e "  ${YELLOW}URL not saved — later: cipi git gitlab-url <url>${NC}"
            fi
            ;;
        bitbucket)
            echo -e "  An access token of the workspace ${DIM}(Workspace settings → Access tokens)${NC}, pasted as it is,"
            echo -e "  or an API token of your Atlassian account, pasted as ${BOLD}email:token${NC}"
            echo -e "  ${CYAN}https://id.atlassian.com/manage-profile/security/api-tokens${NC}"
            echo -e "    Scopes              ${BOLD}Repositories: Admin${NC}  ${DIM}(deploy keys)${NC}"
            echo -e "                        ${BOLD}Webhooks: Read and write${NC}"
            ;;
        azure)
            echo -e "  ${CYAN}https://dev.azure.com${NC} → User settings → Personal access tokens"
            echo -e "  ${DIM}Azure DevOps has no deploy key per repository: the token adds the server's SSH key to${NC}"
            echo -e "  ${DIM}your account and a service hook to each project, so it must be allowed to manage both${NC}"
            echo -e "  ${DIM}(a token with Full access is).${NC}"
            ;;
        hub)
            echo -e "  In your Hub: Settings → Access tokens → a token with ${BOLD}Use the API too${NC} ticked"
            echo -e "    Role                ${BOLD}Owner or Maintainer${NC} of the projects you will deploy"
            echo -en "  ${BOLD}Address of your Hub${NC} ${DIM}(https://hub.example.com; Enter = skip)${NC}: "
            read -r url < /dev/tty
            url=$(printf '%s' "$url" | tr -d '[:space:]')
            if [[ -z "$url" ]] || ! /usr/local/bin/cipi git hub-url "$url" < /dev/tty; then
                echo -e "  ${DIM}Skipped. Later: cipi git hub-url <url>, then cipi git hub-token <token>${NC}"
                echo ""
                return 0
            fi
            ;;
    esac
    echo ""
    echo -en "  ${BOLD}Paste the ${label} token${NC} ${DIM}(not shown; Enter = skip)${NC}: "
    read -rs token < /dev/tty
    echo ""
    token=$(printf '%s' "$token" | tr -d '[:space:]')
    if [[ -z "$token" ]]; then
        echo -e "  ${DIM}Skipped. Later: cipi git ${provider}-token <token>${NC}"
        echo ""
        return 0
    fi
    if /usr/local/bin/cipi git "${provider}-token" "$token" < /dev/tty; then
        echo -e "  ${GREEN}✓ ${label} token saved${NC} ${DIM}— new apps get their deploy key and webhook by themselves (cipi git status)${NC}"
    else
        echo -e "  ${YELLOW}The token was not saved — see above.${NC} Later: ${CYAN}cipi git ${provider}-token <token>${NC}"
    fi
    echo ""
    return 0
}

# The server's own domain (cipi server domain): a wildcard record that points
# here. Asked once, recommended, never required (Enter skips it): it is the one
# way every type of app has a Git webhook. `cipi server domain set` checks the DNS itself
# and stops when the wildcard does not reach this server.
SETUP_SERVER_DOMAIN=""
_setup_server_domain() {
    local d
    echo -e "  ${BOLD}Recommended — a domain for the server itself${NC}"
    echo -e "  ${DIM}A wildcard DNS record that points here: ${NC}*.example.com${DIM} — or a level down, ${NC}*.cipi.example.com${DIM} — → ${SERVER_IP}.${NC}"
    echo -e "  ${DIM}With it Cipi answers the Git webhook of every app itself, on webhooks.<domain>/<app>: a Laravel${NC}"
    echo -e "  ${DIM}project needs no cipi/agent, a custom PHP app has a webhook too (it has no other), and the DNS,${NC}"
    echo -e "  ${DIM}the certificate or the basic auth of an app cannot stop its deploys. The panel API has a name${NC}"
    echo -e "  ${DIM}(api.<domain>), and a branch can have a preview with a host and a database of its own.${NC}"
    echo -e "  ${DIM}Best a domain that no app uses. It can be added later.${NC}"
    echo ""
    _has_tty || { echo -e "  ${DIM}Later: cipi server domain set *.example.com${NC}"; echo ""; return 0; }
    while true; do
        echo -en "  ${BOLD}Wildcard domain${NC} ${DIM}(*.example.com; Enter = skip)${NC}: "
        read -r d < /dev/tty
        d=$(printf '%s' "$d" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')
        if [[ -z "$d" ]]; then
            echo -e "  ${DIM}Skipped. Recommended before the first app: cipi server domain set *.example.com${NC}"
            echo ""
            return 0
        fi
        d="${d#\*.}"
        [[ "$d" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] && break
        echo -e "  ${RED}Not a valid domain${NC}"
    done
    echo ""
    if /usr/local/bin/cipi server domain set "*.${d}" < /dev/tty; then
        SETUP_SERVER_DOMAIN="$d"
    else
        echo -e "  ${YELLOW}The server domain was not set — see above.${NC} Later: ${CYAN}cipi server domain set '*.${d}'${NC}"
    fi
    echo ""
    return 0
}

_setup_optional_wizard() {
    _setup_git_token || true
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    _setup_server_domain || true
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo -e "  ${BOLD}Optional — a browser instead of SSH${NC}"
    echo -e "  ${DIM}Two layers, each a yes/no now or one command later. Both need a DNS A record of their own → ${SERVER_IP}.${NC}"
    echo ""
    if _has_tty; then
        echo -e "  ${BOLD}Panel API${NC} ${DIM}— REST + MCP for the web GUI, cipi-cli, CI and AI agents (~2 min)${NC}"
        if _ask_yn "Install the panel API now?"; then
            _setup_run_panel api
        fi
        echo ""
        echo -e "  ${BOLD}Web GUI${NC} ${DIM}— the control panel; it manages this server (and others) through their API${NC}"
        if _ask_yn "Install the web GUI on this server now?"; then
            _setup_run_panel gui
        fi
        echo ""
    fi
    echo -e "  ${BOLD}Later, whenever you want${NC}"
    echo -e "  ${CYAN}cipi server domain set '*.yourdomain.com'${NC}  recommended: a Git webhook for every app, api.<domain>, previews of a branch"
    echo -e "  ${CYAN}cipi api api.yourdomain.com${NC}      panel API — DNS check, install, HTTPS and a token in one go"
    echo -e "  ${CYAN}cipi gui panel.yourdomain.com${NC}    web GUI — DNS check, install and HTTPS in one go"
    if [[ "$DATABASE" == "none" ]]; then
        echo -e "  ${CYAN}cipi db install mariadb${NC}          a database server here after all (or pgsql)"
    else
        echo -e "  ${CYAN}cipi db install pgsql${NC}            PostgreSQL next to MariaDB"
    fi
    echo -e "  ${CYAN}cipi search install${NC}              Meilisearch for Laravel Scout"
    echo -e "  ${DIM}Docs: https://cipi.sh/docs · GUI: https://github.com/cipi-sh/gui${NC}"
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
}

# Ask the domain, run `cipi api|gui <domain>` (it checks the DNS first and
# stops when the name does not point here), offer another go on failure.
_setup_run_panel() {
    local what="$1" domain suggested=""
    # The API on a server with a domain of its own: api.<that domain>, already
    # under the wildcard — Enter takes it.
    [[ "$what" == "api" && -n "${SETUP_SERVER_DOMAIN:-}" ]] && suggested="api.${SETUP_SERVER_DOMAIN}"
    while true; do
        if [[ -n "$suggested" ]]; then
            echo -en "  ${BOLD}Domain for the ${what}${NC} ${DIM}(Enter = ${suggested}; - = skip)${NC}: "
        else
            echo -en "  ${BOLD}Domain for the ${what}${NC} ${DIM}(A record → ${SERVER_IP}; empty = skip)${NC}: "
        fi
        read -r domain < /dev/tty
        domain=$(printf '%s' "$domain" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')
        if [[ -n "$suggested" ]]; then
            [[ -z "$domain" ]] && domain="$suggested"
            [[ "$domain" == "-" ]] && domain=""
        fi
        if [[ -z "$domain" ]]; then
            echo -e "  ${DIM}Skipped. Later: cipi ${what} <domain>${NC}"
            return 0
        fi
        [[ "$domain" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] && break
        echo -e "  ${RED}Not a valid domain${NC}"
    done
    echo ""
    if /usr/local/bin/cipi "$what" "$domain" < /dev/tty; then
        return 0
    fi
    echo ""
    echo -e "  ${YELLOW}The ${what} setup did not complete — see above.${NC} Later: ${CYAN}cipi ${what} ${domain}${NC}"
    if _ask_yn "Try again?"; then
        _setup_run_panel "$what"
    fi
    return 0
}

# ── MAIN ──────────────────────────────────────────────────────

main() {
    # Fetch version early for logo display
    BUILD=$(curl -fsSL "https://raw.githubusercontent.com/${REPO}/refs/heads/${BRANCH}/version.md" 2>/dev/null | tr -d '[:space:]')
    [[ -z "$BUILD" ]] && BUILD="?"

    show_logo
    check_requirements
    collect_ssh_hardening
    collect_ssh_keys
    collect_database
    confirm_plan
    install_basics
    setup_swap
    setup_system
    setup_ssh
    install_nginx
    install_firewall
    install_database
    install_php
    install_composer
    install_deployer
    install_nodejs
    install_supervisor
    install_valkey
    install_certbot
    install_cipi
    setup_pam || echo -e "${YELLOW}⚠ setup_pam failed, continuing...${NC}"
    setup_cron || echo -e "${YELLOW}⚠ setup_cron failed, continuing...${NC}"
    final_summary
}

main
