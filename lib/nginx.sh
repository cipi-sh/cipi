#!/bin/bash
#############################################
# Cipi — Nginx helpers (mainline repo + HTTP/2 bomb mitigation)
#############################################

# Minimum nginx version that ships max_headers (HTTP/2 bomb fix).
[[ -z "${_NGINX_MIN_VERSION:-}" ]] && readonly _NGINX_MIN_VERSION="1.29.8"

nginx_installed_version() {
    nginx -v 2>&1 | sed -n 's/.*nginx\///p' | awk '{print $1}'
}

nginx_version_at_least() {
    local ver="${1:-}" min="${2:-$_NGINX_MIN_VERSION}"
    [[ -z "$ver" ]] && return 1
    [[ "$(printf '%s\n' "$min" "$ver" | sort -V | head -1)" == "$min" ]]
}

# ── Security state ───────────────────────────────────────────
# nginx_security_floor (lib/common.sh) is the oldest release with every fix
# Cipi knows about. nginx.org packages carry the upstream version
# ("1.31.9-1~noble"), so the version says whether the fixes are in. The
# Ubuntu archive's ("1.24.0-2ubuntu7.20") get them backported under an old
# version: there the number says nothing, and Cipi's nightly update — which
# follows nginx.org — does not reach them.

[[ -z "${_NGINX_PROC:-}" ]] && readonly _NGINX_PROC="/proc"

nginx_package_version() { dpkg-query -W -f='${Version}' nginx 2>/dev/null || true; }

nginx_is_distro_build() {
    local pkg="${1:-$(nginx_package_version)}"
    cipi_pkg_from_archive "$pkg"
}

# "<state> <version>": patched | vulnerable | distro | none.
nginx_security_state() {
    local ver
    command -v nginx >/dev/null 2>&1 || { echo "none -"; return 0; }
    ver=$(nginx_installed_version 2>/dev/null || true)
    [[ -n "$ver" ]] || { echo "none -"; return 0; }
    if nginx_is_distro_build; then
        echo "distro ${ver}"
    elif nginx_version_at_least "$ver" "$(nginx_security_floor)"; then
        echo "patched ${ver}"
    else
        echo "vulnerable ${ver}"
    fi
}

# True while an nginx process still runs a binary that is no longer the one
# on disk. A package upgrade replaces /usr/sbin/nginx and asks the running
# master to start the new one (USR2); when that fails the package only
# prints a line, and when it works the old workers stay for as long as a
# connection of theirs is open — a WebSocket, for hours. Either way the
# fixes just installed are not what answers requests.
nginx_running_binary_stale() {
    local pid exe
    for pid in $(pgrep -x nginx 2>/dev/null || true); do
        exe=$(readlink "${_NGINX_PROC}/${pid}/exe" 2>/dev/null || true)
        [[ "$exe" == *"(deleted)" ]] && return 0
    done
    return 1
}

# After an upgrade or a config change: test, then make sure what runs is the
# binary on disk. A reload where that is already so; a restart (every
# connection dropped, well under a second) where an old binary is still in
# memory after a short wait for its workers to finish.
#   0 = running the current binary   1 = config refused, nothing touched
#   2 = nginx did not come back
nginx_activate() {
    local i wait="${_NGINX_STALE_WAIT:-10}"
    nginx -t >/dev/null 2>&1 || return 1
    if systemctl is-active --quiet nginx 2>/dev/null; then
        for (( i = 0; i < wait; i++ )); do
            nginx_running_binary_stale || break
            sleep 1
        done
        if nginx_running_binary_stale; then
            echo "  The nginx binary from before the upgrade is still running — restarting nginx"
            systemctl restart nginx 2>/dev/null || return 2
        else
            systemctl reload nginx 2>/dev/null || systemctl restart nginx 2>/dev/null || return 2
        fi
    else
        systemctl restart nginx 2>/dev/null || return 2
    fi
    systemctl is-active --quiet nginx 2>/dev/null || return 2
    return 0
}

# Config files (as nginx loads them) that turn HTTP/2 on. A vhost of Cipi 4
# and 5 never does (`listen 443 ssl;`, and nginx has it off by default since
# 1.25.1): what this finds is Cipi's own switch (`cipi nginx http2 on`, one
# file in conf.d), or was written by hand, or by Cipi 3.
nginx_http2_listeners() {
    nginx -T 2>/dev/null | awk '
        /^# configuration file / { f = $4; sub(/:$/, "", f); next }
        /^[[:space:]]*#/ { next }
        /^[[:space:]]*http2[[:space:]]+on[[:space:]]*;/ { print f; next }
        /^[[:space:]]*listen[[:space:]][^;#]*[[:space:]]http2([[:space:]]|;)/ { print f }' | sort -u
}

# The same without Cipi's switch: HTTP/2 turned on by something Cipi did not write.
nginx_http2_foreign() {
    nginx_http2_listeners | grep -vxF "$CIPI_NGINX_HTTP2_CONF" || true
}

# Config files that listen for QUIC (HTTP/3) and are not Cipi's doing: neither
# its file in conf.d nor the two lines `cipi nginx http3 on` writes in a vhost.
nginx_http3_foreign() {
    nginx -T 2>/dev/null | awk -v ours="$CIPI_NGINX_HTTP3_CONF" '
        /^# configuration file / { f = $4; sub(/:$/, "", f); next }
        /^[[:space:]]*#/ { next }
        /^[[:space:]]*listen[[:space:]][^;#]*[[:space:]]quic([[:space:]]|;)/ {
            if (f == ours || $0 == "    listen 443 quic;" || $0 == "    listen [::]:443 quic;") next
            print f
        }' | sort -u
}

# Fails without touching the keyring already there: a download that breaks
# half way used to leave an empty one, and apt then refused the repository.
nginx_setup_mainline_repo() {
    local os; os=$(cipi_os_id)
    apt-get install -y -qq curl gnupg2 ca-certificates lsb-release "$([[ "$os" == debian ]] && echo debian-archive-keyring || echo ubuntu-keyring)" 2>/dev/null || true

    local keyring=/usr/share/keyrings/nginx-archive-keyring.gpg tmp
    tmp=$(mktemp "${keyring}.XXXXXX") || return 1
    if curl -fsSL --max-time 60 https://nginx.org/keys/nginx_signing.key 2>/dev/null \
            | gpg --dearmor > "$tmp" 2>/dev/null && [[ -s "$tmp" ]]; then
        chmod 644 "$tmp"
        mv -f "$tmp" "$keyring"
    else
        rm -f "$tmp"
        if [[ ! -s "$keyring" ]]; then
            echo "  ERROR: could not download the nginx.org signing key (https://nginx.org/keys/nginx_signing.key)" >&2
            return 1
        fi
    fi

    echo "deb [signed-by=/usr/share/keyrings/nginx-archive-keyring.gpg] \
https://nginx.org/packages/mainline/${os} $(lsb_release -cs) nginx" \
        > /etc/apt/sources.list.d/nginx.list

    echo -e "Package: *\nPin: origin nginx.org\nPin: release o=nginx\nPin-Priority: 900\n" \
        > /etc/apt/preferences.d/99nginx

    apt-get update -qq 2>/dev/null || true
}

nginx_ensure_sites_layout() {
    # nginx.org packages ship conf.d/ only; Cipi uses Debian-style sites-* dirs.
    mkdir -p /etc/nginx/sites-available /etc/nginx/sites-enabled /var/www/html
    rm -f /etc/nginx/conf.d/default.conf
}

nginx_write_global_conf() {
    local worker_processes="${1:-$(nproc)}"

    cat > /etc/nginx/nginx.conf <<NGINXEOF
user www-data;
worker_processes ${worker_processes};
# Headroom for long-lived connections — see the same pair in setup.sh and in
# _ensure_nginx_ws_limits (lib/common.sh). A WebSocket holds two nginx
# connections and a descriptor each for as long as it stays open.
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
}

# Makes an nginx.conf written for the Ubuntu archive's nginx load on
# nginx.org's, in place, keeping everything else in it: without the
# modules-enabled include and the headers-more directives (that module is
# Ubuntu's), with max_headers. Prints the result; the caller decides.
nginx_conf_for_mainline() {
    local conf="${1:-/etc/nginx/nginx.conf}" has_max=0 after_tokens=0
    [[ -f "$conf" ]] || return 1
    grep -qE '^[[:space:]]*max_headers[[:space:]]' "$conf" && has_max=1
    # max_headers goes after server_tokens, where Cipi's template has it; in
    # a file without that line, first thing in the http block.
    grep -qE '^[[:space:]]*server_tokens[[:space:]]' "$conf" && after_tokens=1
    awk -v has_max="$has_max" -v after_tokens="$after_tokens" '
        /^[[:space:]]*include[[:space:]]+\/etc\/nginx\/modules-enabled\// { next }
        /^[[:space:]]*more_(clear|set)_(input_)?headers[[:space:]]/ { next }
        { print }
        !has_max && !added && after_tokens && /^[[:space:]]*server_tokens[[:space:]]/ {
            match($0, /^[[:space:]]*/)
            print substr($0, 1, RLENGTH) "max_headers 1000;"
            added = 1
        }
        !has_max && !added && !after_tokens && /^[[:space:]]*http[[:space:]]*\{[[:space:]]*$/ {
            print "    max_headers 1000;"
            added = 1
        }' "$conf"
}

# What would stop nginx.org's nginx from loading this server's configuration
# and that the move does not fix by itself: headers-more directives (the
# module is Ubuntu's, and Cipi installed it) in a file other than nginx.conf
# — a vhost or a snippet somebody wrote. One "<file>: <directive>" per line.
nginx_mainline_blockers() {
    nginx -T 2>/dev/null | awk -v main="/etc/nginx/nginx.conf" '
        /^# configuration file / { f = $4; sub(/:$/, "", f); next }
        /^[[:space:]]*#/ { next }
        f != main && /^[[:space:]]*more_(clear|set)_(input_)?headers[[:space:]]/ { print f ": " $1 }' | sort -u
}

# Move to nginx.org mainline and make nginx.conf load on it (max_headers,
# no headers-more). Named after the reason it was written (4.5.9); since
# 5.9.1 also the way a server on the Ubuntu archive's nginx gets to
# nginx_security_floor. Idempotent — safe to re-run.
nginx_upgrade_mainline_for_http2_bomb() {
    local cur_ver workers candidate conf=/etc/nginx/nginx.conf backup tmp rc

    cur_ver=$(nginx_installed_version 2>/dev/null || echo "")
    if [[ -n "$cur_ver" ]] \
       && nginx_version_at_least "$cur_ver" \
       && ! nginx_is_distro_build \
       && grep -qE '^\s*max_headers\s' "$conf" 2>/dev/null \
       && ! grep -q 'more_clear_headers' "$conf" 2>/dev/null; then
        echo "  Nginx ${cur_ver} with max_headers already configured — nothing to do"
        return 0
    fi

    workers=$(grep -E '^worker_processes' "$conf" 2>/dev/null \
        | awk '{print $2}' | tr -d ';')
    [[ -z "$workers" || "$workers" == "auto" ]] && workers=$(nproc)

    # Two things are looked at while the archive's nginx is still the one
    # installed, because after the swap there is no going back to ask it. A
    # configuration it already refuses: nothing here could tell its own
    # damage from what was there. And directives only its modules know, in
    # files this does not rewrite: nginx.org's binary would refuse them, and
    # if removing the archive's packages stopped nginx it would stay down.
    if nginx_is_distro_build; then
        local blockers
        if ! nginx -t >/dev/null 2>&1; then
            echo "  ERROR: nginx -t already fails on this server — fix the configuration first (nginx -t), then: cipi nginx upgrade"
            return 1
        fi
        blockers=$(nginx_mainline_blockers || true)
        if [[ -n "$blockers" ]]; then
            echo "  ERROR: these files use the headers-more module, which nginx.org's nginx does not have — nginx left as it is:"
            while IFS= read -r candidate; do echo "    ${candidate}"; done <<< "$blockers"
            echo "  Remove those directives (or the files), then: cipi nginx upgrade"
            return 1
        fi
    fi

    echo "  Configuring nginx.org mainline repository..."
    nginx_setup_mainline_repo || return 1

    candidate=$(apt-cache policy nginx 2>/dev/null | awk '/Candidate:/{print $2}')
    if [[ -z "$candidate" || "$candidate" == "(none)" ]] || nginx_is_distro_build "$candidate"; then
        echo "  ERROR: nginx mainline package not available from APT (candidate: ${candidate:-none})."
        echo "  nginx left as it is — check the nginx.org repository / network."
        return 1
    fi
    echo "  nginx candidate: ${candidate}"

    # One apt transaction: nginx.org's nginx in, Ubuntu's headers-more module
    # out (it is built for the distro nginx). Simulated first — if apt cannot
    # do all of it, nothing is removed and nginx stays as it is.
    local -a want=(nginx)
    if dpkg-query -W -f='${db:Status-Status}' libnginx-mod-http-headers-more-filter 2>/dev/null | grep -q '^installed$'; then
        want+=(libnginx-mod-http-headers-more-filter-)
    fi
    export DEBIAN_FRONTEND=noninteractive
    if ! apt-get install -s -qq "${want[@]}" >/dev/null 2>&1; then
        echo "  ERROR: apt cannot resolve the move to nginx.org mainline — nginx left as it is."
        echo "  See why: apt-get install -s ${want[*]}"
        return 1
    fi

    backup="${conf}.cipi-$(date +%Y%m%d%H%M%S).bak"
    cp -p "$conf" "$backup" 2>/dev/null || backup=""

    # --force-confold: nginx.conf and the other files in /etc/nginx are in
    # both packages; without it dpkg stops to ask which one to keep.
    if ! apt-get -o DPkg::Lock::Timeout=300 install -y -qq \
            -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
            "${want[@]}" 2>/dev/null; then
        echo "  ERROR: failed to install nginx from the nginx.org mainline repository."
        return 1
    fi
    nginx_ensure_sites_layout

    cur_ver=$(nginx_installed_version 2>/dev/null || echo "")
    if [[ -n "$cur_ver" ]] && ! nginx_version_at_least "$cur_ver"; then
        echo "  WARNING: installed nginx ${cur_ver} is below ${_NGINX_MIN_VERSION} (max_headers may be missing)."
    fi

    # The running nginx is still the old binary here (the new one cannot
    # start on a config with headers-more in it), or stopped by the removal
    # of Ubuntu's packages: nginx_activate below settles both.
    # The config already there, adapted; Cipi's own template only where the
    # adapted one does not load.
    if ! { grep -qE '^\s*max_headers\s' "$conf" 2>/dev/null && nginx -t >/dev/null 2>&1; }; then
        echo "  Adapting ${conf} (max_headers, no headers-more module)..."
        tmp=$(mktemp) || return 1
        if nginx_conf_for_mainline "$conf" > "$tmp" 2>/dev/null && [[ -s "$tmp" ]]; then
            cat "$tmp" > "$conf"
        fi
        rm -f "$tmp"
        declare -f _ensure_nginx_octane_map >/dev/null && { _ensure_nginx_octane_map >/dev/null 2>&1 || true; }
        if ! nginx -t >/dev/null 2>&1; then
            echo "  The adapted config does not load — writing Cipi's nginx.conf${backup:+ (the previous one: ${backup})}"
            nginx_write_global_conf "$workers"
            # The template has the WebSocket map: the snippet would define it twice.
            declare -f _ensure_nginx_octane_map >/dev/null && { _ensure_nginx_octane_map >/dev/null 2>&1 || true; }
        fi
    fi

    systemctl enable nginx 2>/dev/null || true
    rc=0
    nginx_activate || rc=$?
    if [[ "$rc" -eq 1 ]]; then
        nginx -t 2>&1 | sed 's/^/    /' || true
        echo "  ERROR: nginx -t failed after the upgrade — review ${conf}${backup:+ (before the upgrade: ${backup})}"
        return 1
    fi
    if [[ "$rc" -ne 0 ]]; then
        echo "  ERROR: nginx did not come back after the upgrade — systemctl status nginx"
        return 1
    fi
    echo "  Nginx upgraded to $(nginx_installed_version 2>/dev/null || echo unknown)"
    return 0
}

# Everything a security release of nginx asks of a Cipi server, in one call:
# nginx.org mainline at nginx_security_floor or newer, and that binary — not
# the one from before — answering requests. For the 5.9.1 migration and for
# whoever wants to run it by hand; `cipi nginx upgrade` does the same with a
# preview and a question.
#   0 = at or above the floor and running it   1 = not there
nginx_security_upgrade() {
    local floor ver rc=0
    floor=$(nginx_security_floor)
    command -v nginx >/dev/null 2>&1 || { echo "  nginx is not installed — nothing to do"; return 0; }
    ver=$(nginx_installed_version 2>/dev/null || true)

    if nginx_is_distro_build; then
        echo "  nginx ${ver:-?} is the $(cipi_os_name) archive build ($(nginx_package_version)) — moving to nginx.org mainline..."
        nginx_upgrade_mainline_for_http2_bomb || return 1
    else
        if [[ -n "$ver" ]] && nginx_version_at_least "$ver" "$floor"; then
            echo "  nginx ${ver} is at or above ${floor}"
        else
            echo "  nginx ${ver:-?} is below ${floor} — upgrading from nginx.org mainline..."
            nginx_setup_mainline_repo || return 1
            DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y -qq \
                -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
                --only-upgrade nginx 2>/dev/null \
                || { echo "  ERROR: apt could not upgrade nginx"; return 1; }
        fi
        nginx_activate || rc=$?
        case "$rc" in
            0) : ;;
            1) echo "  ERROR: nginx -t fails — the package is installed, the running nginx was not touched. Fix the config, then: systemctl restart nginx"
               return 1 ;;
            *) echo "  ERROR: nginx did not come back — systemctl status nginx"
               return 1 ;;
        esac
    fi

    ver=$(nginx_installed_version 2>/dev/null || true)
    if [[ -z "$ver" ]] || ! nginx_version_at_least "$ver" "$floor"; then
        echo "  ERROR: nginx is ${ver:-unknown}, still below ${floor} — the repository may not have it yet for this $(cipi_os_name) release; later: cipi nginx upgrade"
        return 1
    fi
    echo "  nginx ${ver} running (floor ${floor})"
    return 0
}

# ── Catch-all default server ─────────────────────────────────
#
# Without an explicit default_server for a port, nginx answers any request
# matching no server_name with the *first* vhost it loaded for that port. On
# :80 the installer already claims the default with the "Server Up" page, but
# :443 has never had one — so an HTTPS request carrying an unknown Host (a
# direct hit on the IP, a scanner, a stray Cloudflare origin request) lands on
# whichever app happens to sort first. For a wildcard multi-tenant app that
# means the tenant resolver receives a hostname it cannot parse and the
# request errors out inside someone else's application.
#
# Cipi's block claims the default only for ports that do not already have one,
# and closes the connection without a response (444).

[[ -z "${_NGINX_DEFAULT_SITE:-}" ]] && readonly _NGINX_DEFAULT_SITE="/etc/nginx/sites-available/000-cipi-default"
[[ -z "${_NGINX_DEFAULT_LINK:-}" ]] && readonly _NGINX_DEFAULT_LINK="/etc/nginx/sites-enabled/000-cipi-default"

nginx_default_server_enabled() { [[ -L "$_NGINX_DEFAULT_LINK" || -f "$_NGINX_DEFAULT_LINK" ]]; }

# Name of the vhost claiming default_server on <port>, ignoring Cipi's own
# block. nginx allows exactly one per port — a second is a hard config error.
nginx_default_server_owner() {
    local port="$1" f claims
    for f in /etc/nginx/sites-enabled/* /etc/nginx/conf.d/*.conf; do
        [[ -f "$f" || -L "$f" ]] || continue
        [[ "$(basename "$f")" == "000-cipi-default" ]] && continue
        # A default server for QUIC (443/udp: cipi nginx http3) is another
        # socket's: it does not answer what comes over TCP. Read whole, then
        # looked at: grep -q on a pipe closes it at the first line.
        claims=$(grep -E "^[[:space:]]*listen[[:space:]]+(\[::\]:)?${port}\b[^;#]*\bdefault_server\b" "$f" 2>/dev/null \
            | grep -vE '[[:space:]]quic([[:space:]]|;)' || true)
        if [[ -n "$claims" ]]; then
            basename "$f"
            return 0
        fi
    done
    return 1
}

# Write the catch-all for whichever of :80 / :443 is still unclaimed.
#   0 = written
#   2 = nothing to claim (both ports already have a default server)
#   1 = could not write the file
nginx_write_default_server() {
    local ver with_ssl=true wrote=false
    ver=$(nginx_installed_version 2>/dev/null || echo "")
    # ssl_reject_handshake needs nginx >= 1.19.4; without it a certificate-less
    # TLS server block would refuse to load at all.
    if [[ -n "$ver" ]] && ! nginx_version_at_least "$ver" "1.19.4"; then
        with_ssl=false
    fi

    mkdir -p /etc/nginx/sites-available /etc/nginx/sites-enabled 2>/dev/null || true
    if ! : > "$_NGINX_DEFAULT_SITE" 2>/dev/null; then
        # Say what actually happened. Reporting "already claimed" here would be
        # a plain lie, and the kind that sends someone hunting the wrong vhost.
        error "Cannot write ${_NGINX_DEFAULT_SITE}"
        return 1
    fi
    {
        echo "# Managed by Cipi — catch-all for requests matching no app."
        echo "# Disable with: cipi nginx default-server off"
        if ! nginx_default_server_owner 80 >/dev/null; then
            cat <<'EOF'

server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;
    access_log off;
    return 444;
}
EOF
            wrote=true
        fi
        if [[ "$with_ssl" == true ]] && ! nginx_default_server_owner 443 >/dev/null; then
            cat <<'EOF'

server {
    listen 443 ssl default_server;
    listen [::]:443 ssl default_server;
    server_name _;
    ssl_reject_handshake on;
    access_log off;
    return 444;
}
EOF
            wrote=true
        fi
    } > "$_NGINX_DEFAULT_SITE"
    chmod 644 "$_NGINX_DEFAULT_SITE"

    if [[ "$wrote" != true ]]; then
        rm -f "$_NGINX_DEFAULT_SITE"
        return 2
    fi
    return 0
}

nginx_enable_default_server() {
    local wrc=0
    nginx_write_default_server || wrc=$?
    if [[ $wrc -eq 2 ]]; then
        info "Both :80 and :443 already have a default server — nothing to claim."
        return 2
    fi
    if [[ $wrc -ne 0 ]]; then
        return 1
    fi
    ln -sf "$_NGINX_DEFAULT_SITE" "$_NGINX_DEFAULT_LINK"
    if ! nginx -t &>/dev/null; then
        rm -f "$_NGINX_DEFAULT_LINK" "$_NGINX_DEFAULT_SITE"
        error "nginx config test failed with the catch-all enabled — reverted, nothing changed."
        nginx -t 2>&1 | sed 's/^/  /'
        return 1
    fi
    systemctl reload nginx 2>/dev/null || true
    return 0
}

nginx_disable_default_server() {
    rm -f "$_NGINX_DEFAULT_LINK" "$_NGINX_DEFAULT_SITE"
    nginx -t &>/dev/null && systemctl reload nginx 2>/dev/null || true
    return 0
}

_nginx_default_server_report() {
    echo -e "\n${BOLD}Nginx default server${NC} ${DIM}(who answers a request matching no app)${NC}\n"
    local port owner
    for port in 80 443; do
        if owner=$(nginx_default_server_owner "$port"); then
            printf "  :%-4s ${CYAN}%s${NC}\n" "$port" "$owner"
        elif nginx_default_server_enabled && grep -qE "listen (\[::\]:)?${port}\b" "$_NGINX_DEFAULT_SITE" 2>/dev/null; then
            printf "  :%-4s ${GREEN}%s${NC} ${DIM}(empty reply, 444)${NC}\n" "$port" "cipi catch-all"
        else
            printf "  :%-4s ${YELLOW}%s${NC}\n" "$port" "none — the first vhost loaded answers"
        fi
    done
    echo ""
    if nginx_default_server_enabled; then
        echo -e "  ${DIM}Disable: ${CYAN}cipi nginx default-server off${NC}"
    else
        echo -e "  ${DIM}Enable:  ${CYAN}cipi nginx default-server on${NC}"
        echo -e "  ${DIM}Recommended with wildcard/multi-tenant apps, so unmatched hostnames${NC}"
        echo -e "  ${DIM}never reach a tenant resolver that cannot parse them.${NC}"
    fi
    echo ""
}

# cipi nginx security — where this server stands, without changing anything.
_nginx_security_report() {
    local state ver floor f h2
    read -r state ver <<< "$(nginx_security_state)"
    floor=$(nginx_security_floor)
    echo -e "\n${BOLD}Nginx security${NC}\n"
    case "$state" in
        patched)    echo -e "  nginx ${GREEN}${ver}${NC}  patched ${DIM}(nginx.org mainline, ${floor} or newer)${NC}" ;;
        vulnerable) echo -e "  nginx ${RED}${ver}${NC}  ${RED}VULNERABLE${NC} — ${floor} has the fixes: ${CYAN}cipi nginx upgrade${NC}" ;;
        distro)     echo -e "  nginx ${YELLOW}${ver}${NC}  $(cipi_os_name) archive build ($(nginx_package_version)) — not what Cipi's nightly update follows: ${CYAN}cipi nginx upgrade${NC} moves it to nginx.org mainline" ;;
        *)          echo -e "  ${DIM}nginx is not installed${NC}\n"; return 0 ;;
    esac
    if nginx_running_binary_stale; then
        echo -e "  ${RED}●${NC} the binary from before the last upgrade is still running: ${CYAN}systemctl restart nginx${NC}"
    else
        echo -e "  ${GREEN}●${NC} the running nginx is the installed binary"
    fi
    # HTTP/2 and HTTP/3: off, their code cannot be reached and its fixes do
    # not matter here; on, they do — and an nginx below the floor lacks them.
    local h3 exposed=""
    h2=$(nginx_http2_foreign || true)
    h3=$(nginx_http3_foreign || true)
    if nginx_http2_enabled; then
        exposed="HTTP/2"
        echo -e "  ${YELLOW}●${NC} HTTP/2 is on ${DIM}(cipi nginx http2)${NC} — the HTTP/2 fixes of a release matter here"
    fi
    if [[ -n "$h2" ]]; then
        exposed="HTTP/2"
        echo -e "  ${YELLOW}●${NC} HTTP/2 is on in config Cipi did not write (the HTTP/2 fixes of a release matter here):"
        while IFS= read -r f; do [[ -n "$f" ]] && echo -e "      ${f}"; done <<< "$h2"
    fi
    if ! nginx_http2_enabled && [[ -z "$h2" ]]; then
        echo -e "  ${GREEN}●${NC} HTTP/2 is off ${DIM}(Cipi's vhosts never enable it — cipi nginx http2 on does)${NC}"
    fi
    if nginx_http3_enabled; then
        exposed="${exposed:+${exposed} and }HTTP/3"
        echo -e "  ${YELLOW}●${NC} HTTP/3 is on ${DIM}(cipi nginx http3)${NC} — the HTTP/3 fixes of a release matter here"
    fi
    if [[ -n "$h3" ]]; then
        [[ "$exposed" == *"HTTP/3"* ]] || exposed="${exposed:+${exposed} and }HTTP/3"
        echo -e "  ${YELLOW}●${NC} HTTP/3 is on in config Cipi did not write (the HTTP/3 fixes of a release matter here):"
        while IFS= read -r f; do [[ -n "$f" ]] && echo -e "      ${f}"; done <<< "$h3"
    fi
    if ! nginx_http3_enabled && [[ -z "$h3" ]]; then
        echo -e "  ${GREEN}●${NC} HTTP/3 is off ${DIM}(443/udp is not listened on — cipi nginx http3 on does)${NC}"
    fi
    if [[ -n "$exposed" && "$state" != "patched" ]]; then
        echo -e "  ${RED}●${NC} ${exposed} on an nginx that is not at ${floor}: the fixes it lacks can be reached — ${CYAN}cipi nginx upgrade${NC}"
    fi
    if [[ -n "$exposed" ]] && ! _nginx_proto_nightly; then
        echo -e "  ${YELLOW}●${NC} ${exposed} on, and nginx's nightly update is off: its next fixes wait for ${CYAN}cipi nginx upgrade${NC} — or ${CYAN}cipi autoupdate on nginx${NC}"
    fi
    echo ""
}

nginx_command() {
    local sub="${1:-status}"; shift||true
    case "$sub" in
        upgrade)
            # shellcheck source=/dev/null
            source "${CIPI_LIB}/stack-upgrade.sh"
            _stack_upgrade nginx "$@"
            ;;
        default-server)
            local action="${1:-status}"
            case "$action" in
                on|enable)
                    if nginx_default_server_enabled; then
                        info "Catch-all default server already enabled"
                        _nginx_default_server_report
                        return 0
                    fi
                    local erc=0
                    nginx_enable_default_server || erc=$?
                    case $erc in
                        0) success "Catch-all default server enabled"
                           log_action "NGINX DEFAULT SERVER: on" ;;
                        2) : ;;   # nothing to claim, already reported
                        *) exit 1 ;;
                    esac
                    _nginx_default_server_report
                    ;;
                off|disable)
                    nginx_default_server_enabled || { info "Catch-all default server already disabled"; return 0; }
                    nginx_disable_default_server
                    success "Catch-all default server disabled"
                    log_action "NGINX DEFAULT SERVER: off"
                    _nginx_default_server_report
                    ;;
                status) _nginx_default_server_report ;;
                *) error "Use: cipi nginx default-server on|off|status"; exit 1 ;;
            esac
            ;;
        status) _nginx_default_server_report ;;
        security) _nginx_security_report ;;
        real-ip|realip) nginx_realip_command "$@" ;;
        http2|http3) nginx_protocol_command "$sub" "$@" ;;
        wildcards|wildcard) nginx_wildcards_command "$@" ;;
        show)  nginx_custom_show "$@" ;;
        edit)  nginx_custom_edit "$@" ;;
        set)   nginx_custom_set "$@" ;;
        reset|unset|clear) nginx_custom_reset "$@" ;;
        *) error "Use: cipi nginx show|edit|set|reset <app> | http2 on|off|status | http3 on|off|status | real-ip cloudflare|off|status | default-server on|off|status | wildcards [--json] | security | upgrade [--yes]"; exit 1 ;;
    esac
}

# ── Names under another app's wildcard ────────────────────────
#   cipi nginx wildcards [--json]   what the wildcard guard holds, and why
#   cipi nginx wildcards sync       write it again from what nginx loads, and reload
# The guard is written by Cipi before every reload (nginx_wildcard_guard_sync,
# lib/common.sh): `sync` is for a vhost changed by hand.
nginx_wildcards_command() {
    local action="status"
    case "${1:-}" in sync|status) action="$1"; shift ;; esac
    parse_args "$@"
    if [[ "$action" == "sync" ]]; then
        reload_nginx || exit 1
        success "Wildcard guard written again from what nginx loads"
    fi
    local plan; plan=$(nginx_wildcard_guard_plan)
    if [[ "${ARG_json:-}" == "true" ]]; then
        local file="${CIPI_NGINX_AVAILABLE}/${CIPI_WILDCARD_GUARD}" active=false
        [[ -L "${CIPI_NGINX_ENABLED}/${CIPI_WILDCARD_GUARD}" ]] && active=true
        printf '%s\n' "$plan" | jq -R -s --arg file "$file" --argjson active "$active" '
            {file: $file, active: $active,
             names: [split("\n")[] | select(. != "") | split("\t") |
                     {name: .[1], wildcard: .[2], vhost: .[3], wildcard_vhost: .[4],
                      https: (.[0] == "both" or (.[0] | test("tcp"))), http3: (.[0] == "both" or (.[0] | test("quic"))),
                      sockets: (if .[0] == "both" then ["tcp4", "tcp6", "quic4", "quic6"]
                                elif .[0] == "tcp" then ["tcp4", "tcp6"]
                                elif .[0] == "quic" then ["quic4", "quic6"]
                                else (.[0] | split("+")) end)}]}'
        return 0
    fi
    echo -e "\n${BOLD}Names under another app's wildcard${NC} ${DIM}(nginx answers a name with the vhosts of the socket a request came in on)${NC}\n"
    if [[ -z "$plan" ]]; then
        echo -e "  ${GREEN}None held${NC} ${DIM}— every name under a wildcard is on the same sockets as the wildcard.${NC}"
        echo ""
        return 0
    fi
    local s k w fk fw where
    while IFS=$'\t' read -r s k w fk fw; do
        [[ -n "$k" ]] || continue
        case "$s" in
            tcp)  where="HTTPS" ;;
            quic) where="HTTP/3" ;;
            both) where="HTTPS and HTTP/3" ;;
            *)    # One address family only: a vhost that was edited by hand.
                  where="${s//+/, }"
                  where="${where//tcp4/HTTPS over IPv4}"; where="${where//tcp6/HTTPS over IPv6}"
                  where="${where//quic4/HTTP\/3 over IPv4}"; where="${where//quic6/HTTP\/3 over IPv6}" ;;
        esac
        printf "  ${CYAN}%-36s${NC} under ${BOLD}%s${NC} (%s) — %s refused, its own vhost (%s) does not answer it\n" "$k" "$w" "$fw" "$where" "$fk"
        if [[ "$s" == tcp || "$s" == both ]] && app_exists "$fk" 2>/dev/null; then
            echo -e "  ${DIM}  HTTPS for it: sudo cipi ssl install ${fk}${NC}"
        elif [[ "$s" != quic && "$s" != tcp && "$s" != both ]]; then
            echo -e "  ${DIM}  Its vhost listens on one address family only there: Cipi writes \"listen 443 …;\" and \"listen [::]:443 …;\" together${NC}"
        fi
    done <<< "$plan"
    echo ""
    echo -e "  ${DIM}Without the guard those requests were answered by the wildcard's app. Plain HTTP always reached the right one.${NC}"
    echo ""
}

# ── The visitor's address behind Cloudflare ───────────────────
#   cipi nginx real-ip cloudflare     trust Cloudflare's edge for the visitor's address
#   cipi nginx real-ip status [--json]
#   cipi nginx real-ip refresh        fetch Cloudflare's ranges again (also every night)
#   cipi nginx real-ip off [--yes]
#   cipi nginx real-ip lock [--yes] [--force]    80/443 from Cloudflare only
#   cipi nginx real-ip unlock                    80/443 open to everyone again
#
# A domain proxied by Cloudflare (the orange cloud) reaches nginx from
# Cloudflare's addresses: the access log, fail2ban, CrowdSec and the app all
# see Cloudflare, not the visitor. With this on, a request that comes from one
# of Cloudflare's ranges is given the address in its CF-Connecting-IP header
# (nginx's real_ip module); a request from anywhere else keeps the address of
# its connection, so the header cannot be forged by connecting to the server
# directly. It is one setting for the whole server, right for the domains
# behind Cloudflare and without effect on the others.
#
# The work is Zero Trust's (lib/zt.sh), without the tunnel: the same file in
# conf.d, the same fail2ban ignore list and CrowdSec whitelist for Cloudflare's
# ranges — a ban on Cloudflare takes every proxied site down — and a refresh
# of the ranges every night. No Cloudflare token is needed: the list is public.

_nginx_realip_load() {
    declare -f _zt_apply_realip >/dev/null 2>&1 || source "${CIPI_LIB}/zt.sh"
}

# on | off, and who keeps it on: real-ip (this command), zero-trust, both, other
# (a real_ip configuration Cipi did not write).
_nginx_realip_state() {
    local on="off" by=""
    # Another source than Cloudflare (lib/realip.sh): a file of its own.
    if [[ -s "${REALIP_CONF:-/etc/nginx/conf.d/cipi-realip.conf}" ]]; then echo "on source"; return 0; fi
    if [[ -s "$ZT_REALIP" ]]; then
        on="on"
        local a=false b=false
        [[ -f "$NGINX_REALIP_CRON" ]] && a=true
        _zt_enabled 2>/dev/null && b=true
        if   $a && $b; then by="both"
        elif $a; then by="real-ip"
        elif $b; then by="zero-trust"
        else by="real-ip"; fi
    elif grep -rqsE '^[[:space:]]*set_real_ip_from[[:space:]]' "$(dirname "$(dirname "$ZT_REALIP")")/nginx.conf" "$(dirname "$ZT_REALIP")" 2>/dev/null; then
        on="on"; by="other"
    fi
    echo "${on} ${by}"
}

nginx_realip_command() {
    local action="${1:-status}"; shift || true
    _nginx_realip_load
    declare -f realip_enable >/dev/null 2>&1 || source "${CIPI_LIB}/realip.sh"
    local state by
    read -r state by <<< "$(_nginx_realip_state)"
    case "$action" in
        sources)              realip_sources_cmd "$@" ;;
        proxy|tunnel|fastly|bunny|cloudfront|url|proxy-protocol) realip_enable "$action" "$@" ;;
        cloudflare|on|enable)
            if [[ "$by" == "source" ]]; then
                error "nginx takes the visitor's address from '$(realip_source)' now — one source for the server: cipi nginx real-ip off first"; exit 1
            fi
            _nginx_realip_enable "$@" ;;
        off|disable)          if [[ "$by" == "source" ]]; then realip_disable "$@"; else _nginx_realip_disable "$@"; fi ;;
        refresh)              if [[ "$by" == "source" ]]; then realip_refresh "$@"; else _nginx_realip_refresh "$@"; fi ;;
        status)
            if [[ "$by" == "source" && " $* " != *" --json "* ]]; then realip_status; else _nginx_realip_status "$@"; fi ;;
        lock)
            if [[ "$by" == "source" ]]; then
                error "The lock is Cloudflare's: it closes 80/443 to everyone but Cloudflare's addresses"
                echo "  For a proxy of your own, the firewall does it: cipi firewall  (allow 80 and 443 from its addresses only)." >&2; exit 1
            fi
            _nginx_realip_lock "$@" ;;
        unlock)               _nginx_realip_unlock "$@" ;;
        *) error "Use: cipi nginx real-ip sources|cloudflare|proxy|tunnel|fastly|bunny|cloudfront|url|proxy-protocol|off|status|refresh|lock|unlock"; exit 1 ;;
    esac
}

_nginx_realip_enable() {
    local state by had="" out
    read -r state by <<< "$(_nginx_realip_state)"
    if [[ "$by" == "other" ]]; then
        error "nginx already has a real_ip configuration that Cipi did not write (set_real_ip_from in /etc/nginx)"
        echo "  Remove it first, or keep it: two of them would trust two lists." >&2
        exit 1
    fi
    if ! nginx -t >/dev/null 2>&1; then
        error "nginx configuration is already invalid — fix it first (nginx -t)"; exit 1
    fi
    step "Fetching Cloudflare's address ranges..."
    _zt_fetch_ips || { error "Could not fetch Cloudflare's ranges (api.cloudflare.com/client/v4/ips) and none are saved"; exit 1; }
    [[ -f "$ZT_REALIP" ]] && had=$(cat "$ZT_REALIP")
    _zt_write_realip || { error "Could not write ${ZT_REALIP}"; exit 1; }
    if ! out=$(nginx -t 2>&1); then
        # Put back what was there: nginx must never be left unable to reload.
        if [[ -n "$had" ]]; then printf '%s\n' "$had" > "$ZT_REALIP"; else rm -f "$ZT_REALIP"; fi
        error "nginx refused the configuration — nothing changed"
        printf '%s\n' "$out" | grep -v 'test is successful\|syntax is ok' | head -3 | sed 's/^/  /' >&2
        exit 1
    fi
    systemctl reload nginx || { error "systemctl reload nginx failed"; exit 1; }
    _zt_write_fail2ban_ignore
    _zt_write_crowdsec_allowlist || true
    cat > "$NGINX_REALIP_CRON" <<'CRONEOF'
# Cipi — Cloudflare's address ranges for nginx real_ip, fail2ban and CrowdSec (cipi nginx real-ip).
23 3 * * * root /usr/local/bin/cipi nginx real-ip refresh >/dev/null 2>&1
CRONEOF
    chmod 644 "$NGINX_REALIP_CRON"
    log_action "NGINX REAL-IP: cloudflare"
    if [[ "$state" == "on" ]]; then
        success "Already on — Cloudflare's ranges refreshed ($(_zt_each_cf_cidr | wc -l) ranges)"
    else
        success "nginx now takes the visitor's address from Cloudflare ($(_zt_each_cf_cidr | wc -l) ranges, refreshed every night)"
    fi
    echo -e "  ${DIM}Logs, fail2ban, CrowdSec and the apps see the visitor for domains proxied by Cloudflare; a direct${NC}"
    echo -e "  ${DIM}connection keeps its own address. PHP-FPM apps read it as REMOTE_ADDR (\$request->ip(), no${NC}"
    echo -e "  ${DIM}TrustProxies change); Octane and Node apps in X-Forwarded-For, as before. A firewall ban stops${NC}"
    echo -e "  ${DIM}direct connections only: a visitor who comes through Cloudflare is blocked at Cloudflare (WAF).${NC}"
}

_nginx_realip_refresh() {
    if [[ ! -f "$NGINX_REALIP_CRON" && ! -f "$ZT_REALIP" ]]; then
        info "real-ip is off — nothing to refresh"
        return 0
    fi
    _zt_refresh
}

# ── 80/443 from Cloudflare only (cipi nginx real-ip lock) ─────
#
# With a domain behind Cloudflare's proxy a visitor comes through Cloudflare —
# its WAF, its DDoS protection — and whoever knows the server's address still
# goes around it: 80 and 443 are open to the world. `cipi zt lock http` closes
# them to everything but Cloudflare's ranges, and needs the Zero Trust tunnel.
# This is that lock without the tunnel: the same UFW rules, written by the
# same function, and the same state (zt.json: lock_http, cf-ips), so that
# everything that knows of that lock knows of this one — `cipi ssl install`
# refuses HTTP-01, the firewall's status shows it, a mesh's lock counts it,
# and the refresh of every night writes the rules again with the ranges of
# the day. lock_http_by says which command holds it.
#
# Off until someone turns it on, and before anything is closed:
#   - real-ip is on (nginx knows the visitor behind Cloudflare);
#   - no app or panel renews its certificate over HTTP-01: Let's Encrypt does
#     not come from Cloudflare, and could not get in any more;
#   - every name of every app goes through Cloudflare: one that does not
#     would stop answering;
#   - Cloudflare's ranges are known: with no list the ports would be closed
#     to everyone.
# --force goes on past the second and the third, which only the operator can
# judge (a name that is not served any more, a certificate left to expire).

_nginx_realip_lock_state() {   # → "<true|false> <real-ip|zero-trust|>"
    local st on by=""
    st=$(_zt_state)
    on=$(jq -r '.lock_http // false' <<< "$st" 2>/dev/null || echo false)
    if [[ "$on" == "true" ]]; then
        by=$(jq -r 'if (.lock_http_by // "") == "real-ip" then "real-ip" else "zero-trust" end' <<< "$st" 2>/dev/null || echo zero-trust)
    else
        on=false
    fi
    echo "${on} ${by}"
}

# Names that would stop answering: they resolve, and not to Cloudflare. One
# per line, "name → address".
_nginx_realip_unproxied() {
    local name ip
    {
        vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.suspended // "") != "true") | ([.value.domain] + (.value.aliases // []))[] | strings' 2>/dev/null || true
        panel_domain api 2>/dev/null || true; echo
        panel_domain gui 2>/dev/null || true; echo
    } | awk 'NF && !seen[$0]++' | while IFS= read -r name; do
        domain_is_wildcard "$name" && continue
        while IFS= read -r ip; do
            [[ -n "$ip" ]] || continue
            ip_is_cloudflare "$ip" || { printf '%s → %s\n' "$name" "$ip"; break; }
        done < <(dns_resolve_ips "$name")
    done
    return 0
}

# The panels whose certificate is Let's Encrypt's over HTTP-01 (certbot
# --nginx): one line each. One served with a certificate of the operator's
# own (cipi api ssl --cert=) renews nothing.
_nginx_realip_panels_http01() {
    local p d
    for p in api gui; do
        d=$(panel_domain "$p" 2>/dev/null) || continue
        [[ -n "$d" ]] || continue
        [[ -s "${CIPI_CUSTOM_CERT_DIR}/cipi-${p}/cert.pem" ]] && continue
        [[ -d "${CIPI_LE_LIVE}/${d}" ]] && echo "the panel $([[ "$p" == api ]] && echo API || echo GUI) (${d})"
    done
    return 0
}

_nginx_realip_lock() {
    parse_args "$@"
    local state by lock lock_by
    read -r state by <<< "$(_nginx_realip_state)"
    read -r lock lock_by <<< "$(_nginx_realip_lock_state)"
    if _zt_enabled 2>/dev/null; then
        error "Zero Trust is enabled: the lock is its own — cipi zt lock http"
        exit 1
    fi
    if [[ "$state" != "on" || "$by" == "other" ]]; then
        error "real-ip is not on: cipi nginx real-ip cloudflare first"
        echo -e "  ${DIM}With 80/443 open to Cloudflare alone, every request comes from Cloudflare: nginx has to be told the visitor behind it.${NC}"
        exit 1
    fi
    if ! command -v ufw >/dev/null 2>&1 || ! grep -q '^Status: active' < <(ufw status 2>/dev/null); then
        error "UFW is not active: there is no firewall for the lock to be written in"
        exit 1
    fi
    if _zt_mesh_holds http; then
        error "80/443 are already closed by the mesh's lock (cipi zt $(_zt_mesh_name) unlock http): it would be opened to Cloudflare"
        exit 1
    fi
    if [[ "$lock" == "true" ]]; then
        _zt_fetch_ips || true
        [[ -n "$(_zt_each_cf_cidr)" ]] && _zt_lock_http_cf_ips
        success "80/443 are already open to Cloudflare only — rules written again ($(_zt_each_cf_cidr | wc -l) ranges)"
        return 0
    fi

    local http01 unproxied
    http01=$(_nginx_realip_panels_http01)
    if [[ "${ARG_force:-}" == "true" ]]; then
        warn "--force: certificates that renew over HTTP-01 will not renew, and names outside Cloudflare will stop answering"
    else
        # Apps: Zero Trust's own check, and its words.
        if ! _zt_lock_http_refuse_http01; then
            echo "  Or a certificate of your own (a Cloudflare Origin certificate, pasted): cipi ssl custom <app> --cert=… --key=…"
            exit 1
        fi
        if [[ -n "$http01" ]]; then
            error "These still renew their certificate over HTTP-01, which Let's Encrypt cannot reach once 80 is open to Cloudflare only:"
            printf '%s\n' "$http01" | sed 's/^/    /'
            echo "  Give each a certificate of your own first (a Cloudflare Origin certificate): cipi api ssl --cert=… --key=…  (cipi gui ssl the same)"
            echo "  Or pass --force if you accept that those certificates will not renew."
            exit 1
        fi
        step "Checking that every name goes through Cloudflare..."
        unproxied=$(_nginx_realip_unproxied)
        if [[ -n "$unproxied" ]]; then
            error "These names do not go through Cloudflare (DNS only, or another address): they would stop answering"
            printf '%s\n' "$unproxied" | sed 's/^/    /'
            echo "  Turn the proxy on for each (the orange cloud), or pass --force if they are not meant to be reached."
            exit 1
        fi
    fi

    step "Fetching Cloudflare's address ranges..."
    _zt_fetch_ips || true
    local n; n=$(_zt_each_cf_cidr | wc -l)
    if [[ "${n:-0}" -lt 1 ]]; then
        error "Cloudflare's ranges are not known (api.cloudflare.com did not answer, and none are saved): nothing changed"
        echo -e "  ${DIM}Without the list the lock would close 80/443 to everyone.${NC}"
        exit 1
    fi
    if [[ "${ARG_yes:-}" != "true" ]]; then
        echo ""
        echo -e "  ${BOLD}80 and 443 will answer Cloudflare only${NC} (${n} ranges, written again every night)."
        echo -e "  A request that does not come through Cloudflare — the server's address typed in a browser, a"
        echo -e "  monitor that calls it directly, Let's Encrypt's HTTP-01 — is dropped. SSH is not touched."
        echo -e "  Back: ${CYAN}cipi nginx real-ip unlock${NC}"
        echo ""
        [[ -t 0 ]] || { error "Pass --yes to lock without a terminal"; exit 1; }
        confirm "Lock 80/443 to Cloudflare?" || { info "Nothing changed"; return 0; }
    fi
    _zt_lock_http_cf_ips
    # The rules are there, or the ports go back to what they were: a lock that
    # wrote nothing has closed them to everyone.
    if ! grep -q 'cipi-zt-http' < <(ufw status 2>/dev/null); then
        _zt_unlock_http_apply
        error "UFW did not take the rules — 80/443 are open as before"
        exit 1
    fi
    local st
    st=$(_zt_state)
    st=$(jq '.lock_http = true | .lock_http_mode = "cf-ips" | .lock_http_by = "real-ip"' <<< "$st")
    _zt_state_write "$st"
    log_action "NGINX REAL-IP LOCK: 80/443 from Cloudflare only (${n} ranges)"
    cipi_notify \
        "Cipi locked HTTP on $(hostname) (Cloudflare only)" \
        "Ports 80/443 answer Cloudflare's addresses only (cipi nginx real-ip lock). Let's Encrypt HTTP-01 cannot renew: DNS-01, or a certificate of your own.\nBack: cipi nginx real-ip unlock\nTime: $(notify_now)" \
        zt_lock_http
    success "80/443 answer Cloudflare only (${n} ranges, written again every night)"
    echo -e "  ${DIM}Back: cipi nginx real-ip unlock${NC}"
    if nginx_http3_enabled; then
        info "HTTP/3 (cipi nginx http3): 443/udp is closed with them — behind Cloudflare, visitors get HTTP/3 from its edge"
    fi
}

_nginx_realip_unlock() {
    parse_args "$@"
    local lock lock_by
    read -r lock lock_by <<< "$(_nginx_realip_lock_state)"
    if [[ "$lock" != "true" ]]; then
        info "80/443 are not locked"
        return 0
    fi
    if _zt_enabled 2>/dev/null; then
        error "Zero Trust is enabled: the lock is its own now — cipi zt unlock http"
        exit 1
    fi
    _zt_unlock_http_apply
    local st
    st=$(_zt_state)
    st=$(jq '.lock_http = false | .lock_http_mode = "" | del(.lock_http_by)' <<< "$st")
    _zt_state_write "$st"
    log_action "NGINX REAL-IP UNLOCK"
    if _zt_mesh_holds http; then
        warn "Cloudflare's lock is off, but the mesh's holds: 80/443 stay closed (cipi zt $(_zt_mesh_name) unlock http)"
        return 0
    fi
    success "80/443 are open to everyone again"
}

_nginx_realip_disable() {
    parse_args "$@"
    local state by
    read -r state by <<< "$(_nginx_realip_state)"
    # Locked to Cloudflare, nginx has to keep knowing the visitor behind it.
    if [[ "$(_nginx_realip_lock_state)" == "true real-ip" ]]; then
        error "80/443 are locked to Cloudflare (cipi nginx real-ip lock): cipi nginx real-ip unlock first"
        exit 1
    fi
    if [[ "$state" == "off" ]]; then
        rm -f "$NGINX_REALIP_CRON"
        info "real-ip is already off"
        return 0
    fi
    if [[ "$by" == "other" ]]; then
        error "The real_ip configuration in /etc/nginx was not written by Cipi — remove it by hand"; exit 1
    fi
    if [[ "$by" == "zero-trust" || "$by" == "both" ]]; then
        # The tunnel delivers every request from Cloudflare: without real_ip all of them are one address.
        rm -f "$NGINX_REALIP_CRON"
        warn "Zero Trust is enabled and needs Cloudflare's real_ip: it stays on until 'cipi zt disable'"
        return 0
    fi
    if systemctl is-active --quiet crowdsec 2>/dev/null || systemctl is-active --quiet fail2ban 2>/dev/null; then
        warn "With a domain still proxied by Cloudflare, every visitor becomes one of Cloudflare's addresses again:"
        warn "CrowdSec or fail2ban could ban Cloudflare itself and take those sites down."
        warn "Turn the proxy off in Cloudflare (DNS only) first."
        if [[ "${ARG_yes:-}" != "true" ]]; then
            [[ -t 0 ]] || { error "Pass --yes to turn it off without a terminal"; exit 1; }
            confirm "Turn real-ip off?" || { info "Nothing changed"; return 0; }
        fi
    fi
    local had=""
    [[ -f "$ZT_REALIP" ]] && had=$(cat "$ZT_REALIP")
    rm -f "$ZT_REALIP"
    if ! nginx -t >/dev/null 2>&1; then
        # A vhost may use what the file defined: nginx stays as it was.
        [[ -n "$had" ]] && printf '%s\n' "$had" > "$ZT_REALIP"
        error "nginx refuses its configuration without the file — nothing changed (nginx -t)"; exit 1
    fi
    systemctl reload nginx || { error "systemctl reload nginx failed"; exit 1; }
    rm -f "$ZT_F2B" "$ZT_CS_WL" "$NGINX_REALIP_CRON"
    if systemctl is-active --quiet fail2ban 2>/dev/null; then
        fail2ban-client reload >/dev/null 2>&1 || true
    fi
    if systemctl is-active --quiet crowdsec 2>/dev/null; then
        systemctl reload crowdsec 2>/dev/null || true
    fi
    log_action "NGINX REAL-IP: off"
    success "real-ip is off — nginx sees the address of each connection"
}

# The state as JSON: `cipi nginx real-ip status --json`, and `real_ip` in
# `cipi firewall status --json` (the panel's Firewall tab).
#   can_disable — `off` would turn it off: on, and kept by this command alone
#                 (Zero Trust needs it; a configuration Cipi did not write is
#                 not Cipi's to remove);
#   bans_active — CrowdSec or fail2ban runs: with a domain still proxied,
#                 turning it off lets them ban Cloudflare (what `off` warns of).
_nginx_realip_json() {
    # Another source than Cloudflare is on: its own answer, same fields (lib/realip.sh).
    if [[ -s "${REALIP_CONF:-/etc/nginx/conf.d/cipi-realip.conf}" ]]; then
        declare -f realip_status_json >/dev/null 2>&1 || source "${CIPI_LIB}/realip.sh"
        realip_status_json; return 0
    fi
    local state by ranges=0 refreshed="" bans=false
    read -r state by <<< "$(_nginx_realip_state)"
    [[ -s "$ZT_REALIP" ]] && ranges=$(grep -c '^set_real_ip_from ' "$ZT_REALIP" 2>/dev/null || true)
    [[ -s "${ZT_IPS_DIR}/v4" ]] && refreshed=$(date -u -r "${ZT_IPS_DIR}/v4" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || true)
    if systemctl is-active --quiet crowdsec 2>/dev/null || systemctl is-active --quiet fail2ban 2>/dev/null; then
        bans=true
    fi
    # locked — 80/443 answer Cloudflare only; lock_by — the command that holds
    # it: "real-ip" (cipi nginx real-ip lock) or "zero-trust" (cipi zt lock http).
    local lock lock_by
    read -r lock lock_by <<< "$(_nginx_realip_lock_state)"
    jq -n -c --arg state "$state" --arg by "$by" --argjson ranges "${ranges:-0}" --arg refreshed "$refreshed" \
          --argjson nightly "$([[ -f "$NGINX_REALIP_CRON" || -f "$ZT_CRON" ]] && echo true || echo false)" \
          --argjson bans "$bans" --argjson lock "${lock:-false}" --arg lock_by "${lock_by:-}" \
          '{locked: $lock, lock_by: (if $lock_by == "" then null else $lock_by end)} +
           {enabled: ($state == "on"), provider: (if $state == "on" and $by != "other" then "cloudflare" else null end),
            header: (if $state == "on" and $by != "other" then "CF-Connecting-IP" else null end),
            kept_by: (if $by == "" then null else $by end), ranges: $ranges,
            refreshed_at: (if $refreshed == "" then null else $refreshed end), nightly_refresh: $nightly,
            can_disable: ($state == "on" and $by == "real-ip"), bans_active: $bans}' \
        | { declare -f realip_sources_json >/dev/null 2>&1 || source "${CIPI_LIB}/realip.sh" 2>/dev/null || true
            if declare -f realip_sources_json >/dev/null 2>&1; then jq -c --argjson s "$(realip_sources_json)" '. + {sources: $s}'; else cat; fi; }
}

_nginx_realip_status() {
    parse_args "$@"
    local state by ranges=0 refreshed=""
    if [[ "${ARG_json:-}" == "true" ]]; then
        _nginx_realip_json | jq .
        return 0
    fi
    read -r state by <<< "$(_nginx_realip_state)"
    [[ -s "$ZT_REALIP" ]] && ranges=$(grep -c '^set_real_ip_from ' "$ZT_REALIP" 2>/dev/null || true)
    [[ -s "${ZT_IPS_DIR}/v4" ]] && refreshed=$(date -u -r "${ZT_IPS_DIR}/v4" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || true)
    echo -e "\n${BOLD}nginx — the visitor's address${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    case "$state $by" in
        "off "*)
            printf "  %-14s %b\n" "real-ip" "${DIM}off${NC} — the address of each connection"
            echo -e "\n  ${DIM}Behind a proxy, a CDN or a tunnel the logs and the app show its addresses, not the visitors'.${NC}"
            echo -e "  ${DIM}Behind Cloudflare:${NC} ${CYAN}cipi nginx real-ip cloudflare${NC}"
            echo -e "  ${DIM}Behind anything else (a proxy, a tunnel, Fastly, bunny.net, CloudFront, the PROXY protocol):${NC} ${CYAN}cipi nginx real-ip sources${NC}" ;;
        "on other")
            printf "  %-14s %b\n" "real-ip" "${YELLOW}on${NC} — a configuration in /etc/nginx that Cipi did not write" ;;
        *)
            printf "  %-14s %b\n" "real-ip" "${GREEN}on${NC} — Cloudflare (CF-Connecting-IP)"
            printf "  %-14s %s\n" "Ranges" "${ranges} trusted${refreshed:+, fetched ${refreshed/T/ }}"
            printf "  %-14s %s\n" "Kept by" "$(case "$by" in zero-trust) echo "Zero Trust (cipi zt)";; both) echo "cipi nginx real-ip and Zero Trust";; *) echo "cipi nginx real-ip";; esac)"
            printf "  %-14s %s\n" "File" "$ZT_REALIP"
            local lock lock_by
            read -r lock lock_by <<< "$(_nginx_realip_lock_state)"
            if [[ "$lock" == "true" ]]; then
                printf "  %-14s %b\n" "80/443" "${GREEN}Cloudflare only${NC} — $([[ "$lock_by" == "real-ip" ]] && echo "cipi nginx real-ip unlock opens them" || echo "Zero Trust's lock (cipi zt unlock http)")"
            else
                printf "  %-14s %b\n" "80/443" "${DIM}open to everyone${NC} — a visitor who knows this server's address goes around Cloudflare"
                echo -e "  ${DIM}To let Cloudflare alone in:${NC} ${CYAN}cipi nginx real-ip lock${NC}"
            fi ;;
    esac
    echo ""
}

# ── HTTP/2 and HTTP/3 ─────────────────────────────────────────
#   cipi nginx http2 on|off|status [--json]
#   cipi nginx http3 on|off|status [--json]
#
# A vhost of Cipi is "listen 443 ssl;": HTTP/1.1 over TLS, and none of the
# HTTP/2 and HTTP/3 code of nginx — where most of its security fixes of 2026
# were — can be reached. That stays the default. Each of the two is one
# setting for the whole server, off until someone turns it on:
#
#   http2   `http2 on;` in conf.d: every HTTPS vhost nginx loads — the apps,
#           the panel, its API — answers HTTP/2 to a client that asks for it,
#           HTTP/1.1 to the others. Nothing is written in a vhost.
#   http3   QUIC on 443/udp, for every app with a certificate: a file in
#           conf.d that holds the socket, two lines and the Alt-Svc header in
#           each app vhost, the port opened in the firewall. The panel and
#           its API stay on TCP.
#
# Both are refused on an nginx that cannot do them (the Ubuntu archive's
# build) or that is below its security floor: turned on, the fixes it lacks
# are what a stranger reaches. Every change is tested with `nginx -t` before
# nginx reloads; refused, every file is put back as it was. What goes in a
# vhost, and the firewall rule, are in lib/common.sh (nginx_vhost_http3,
# nginx_http3_ufw_open): a vhost written again later has the same lines, and
# a Zero Trust lock closes 443/udp with 80/443.

[[ -z "${CIPI_NGINX_SITES:-}" ]] && readonly CIPI_NGINX_SITES="/etc/nginx/sites-available"

nginx_protocol_command() {
    local proto="$1" action="${2:-status}"
    shift || true; shift || true
    unset ARG_json ARG_force
    case "${proto}:${action}" in
        http2:on|http2:enable)   _nginx_http2_on "$@" ;;
        http2:off|http2:disable) _nginx_http2_off "$@" ;;
        http3:on|http3:enable)   _nginx_http3_on "$@" ;;
        http3:off|http3:disable) _nginx_http3_off "$@" ;;
        http2:status|http3:status|http2:--json|http3:--json)
            [[ "$action" == "--json" ]] && set -- --json "$@"
            _nginx_protocol_status "$proto" "$@" ;;
        *) error "Use: cipi nginx ${proto} on|off|status [--json]"; exit 1 ;;
    esac
}

# --force is for whoever stands at the server's shell: the panel runs these
# through sudo as www-data, and never gets past a check, whatever it passes.
_nginx_proto_forced() {
    [[ "${ARG_force:-}" == "true" && "${SUDO_USER:-}" != "www-data" ]]
}

# Why this nginx cannot do it; nothing when it can. `http2 on;` is a
# directive of its own since 1.25.1 (before, a parameter of `listen`), and
# HTTP/3 is a module the Ubuntu archive's nginx is built without.
_nginx_proto_unavailable() {   # http2|http3
    local ver build
    command -v nginx >/dev/null 2>&1 || { echo "nginx is not installed"; return 0; }
    ver=$(nginx_installed_version 2>/dev/null || true)
    build=$(nginx -V 2>&1 || true)
    if [[ "$1" == "http3" ]]; then
        grep -q -- '--with-http_v3_module' <<< "$build" && return 0
        echo "nginx ${ver:-?} is built without HTTP/3 — nginx.org mainline has it: cipi nginx upgrade"
    else
        if grep -q -- '--with-http_v2_module' <<< "$build" && nginx_version_at_least "$ver" "1.25.1"; then return 0; fi
        echo "nginx ${ver:-?} has no http2 directive (1.25.1 and later do) — nginx.org mainline has it: cipi nginx upgrade"
    fi
    return 0
}

# Not on an nginx without the fixes, nor on one nobody updates: nginx is held
# back from Ubuntu's unattended upgrades, and Cipi's nightly update follows
# nginx.org's packages only.
_nginx_proto_require_patched() {   # <HTTP/2|HTTP/3>
    local state ver floor
    read -r state ver <<< "$(nginx_security_state)"
    floor=$(nginx_security_floor)
    case "$state" in
        vulnerable)
            if _nginx_proto_forced; then warn "nginx ${ver} is below ${floor} — --force noted"; return 0; fi
            error "nginx ${ver} is below ${floor}, the release with the latest $1 fixes: with $1 on, what it lacks can be reached"
            echo "  First: cipi nginx upgrade" >&2
            exit 1 ;;
        distro)
            if _nginx_proto_forced; then warn "nginx ${ver} is the $(cipi_os_name) archive's build, which Cipi's nightly update does not reach — --force noted"; return 0; fi
            error "nginx ${ver} is the $(cipi_os_name) archive's build: Cipi cannot tell its patch level, and the nightly update does not reach it"
            echo "  First: cipi nginx upgrade (moves it to nginx.org mainline)" >&2
            exit 1 ;;
    esac
    return 0
}

# True while nginx gets its patch releases every night (cipi autoupdate): on
# unless someone switched it off — and then nobody patches it but the owner.
_nginx_proto_nightly() {
    # shellcheck source=/dev/null
    declare -f autoupdate_enabled >/dev/null 2>&1 || source "${CIPI_LIB}/autoupdate.sh"
    autoupdate_enabled nginx
}

# After one is turned on: whose job its fixes are from now on.
_nginx_proto_patch_note() {   # <HTTP/2|HTTP/3>
    if _nginx_proto_nightly; then
        echo -e "  ${DIM}nginx's $1 fixes now matter on this server: the nightly update keeps it patched (cipi nginx security).${NC}"
    else
        warn "nginx's $1 fixes now matter on this server, and its nightly update is off: cipi autoupdate on nginx"
    fi
}

# nginx's own words when it refuses a configuration, without its two closing lines.
_nginx_proto_reason() {
    printf '%s\n' "${1:-}" | grep -v 'test is successful\|syntax is ok\|test failed' | head -3 \
        | tr -d '\000-\010\013-\037\177' | cut -c1-300 | sed 's/^/  /' >&2 || true
}

# ── Where nginx's files are written ───────────────────────────
# `nginx http2|http3 on|off` write in conf.d (and HTTP/3 in sites-available).
# When that cannot happen the answer is not bash's "Read-only file system" and
# a line number: the first thing tried is what the other commands try (the
# kernel remounts / read-only after a disk error — remount it), and what is
# left is told with its cause. Two causes look the same from inside (EROFS):
# a root filesystem gone read-only, or a caller in a mount namespace of its
# own — a systemd unit with ProtectSystem= / ReadOnlyPaths= (php-fpm as the
# PHP packages ship it: the panel runs `sudo cipi …` from it) — where /etc is
# read-only for that process alone, and fine from a shell on the same server.
_nginx_proto_writable() {   # <dir> … — 0 when every one takes a file; says why when one does not
    local d mine init unit mnt
    for d in "$@"; do
        _cipi_path_writable "$d" && continue
        _cipi_remount_rw "$d" >/dev/null 2>&1 || _cipi_remount_rw / >/dev/null 2>&1 || true
        _cipi_path_writable "$d" && continue
        error "Cannot write in ${d}: it is read-only — nothing changed"
        if command -v findmnt >/dev/null 2>&1; then
            mnt=$(findmnt -n -o SOURCE,TARGET,OPTIONS --target "$d" 2>/dev/null | head -1) || true
            [[ -n "$mnt" ]] && echo "  Mount: ${mnt}" >&2
        fi
        [[ -n "${_CIPI_REMOUNT_ERR:-}" ]] && echo "  Remount read-write failed: ${_CIPI_REMOUNT_ERR}" >&2
        mine=$(readlink "${_NGINX_PROC}/self/ns/mnt" 2>/dev/null) || mine=""
        init=$(readlink "${_NGINX_PROC}/1/ns/mnt" 2>/dev/null) || init=""
        if [[ -n "$mine" && -n "$init" && "$mine" != "$init" ]]; then
            unit=$(grep -oE '[^/]+\.service' "${_NGINX_PROC}/self/cgroup" 2>/dev/null | head -1) || unit=""
            echo "  This command runs in a mount namespace of its own${unit:+ (started by ${unit})}: /etc is read-only for it alone —" >&2
            echo "  systemd ProtectSystem= or ReadOnlyPaths= on that unit. The panel and its API run cipi from php-fpm, which must" >&2
            echo "  not sandbox /etc/nginx. Check: systemctl show ${unit:-<unit>} -p ProtectSystem -p ReadOnlyPaths" >&2
            echo "  (drop-ins: /etc/systemd/system/${unit:-<unit>}.d/), or run this command from a shell on the server." >&2
        else
            echo "  The kernel remounts / read-only after a disk error. Check:" >&2
            echo "    dmesg | grep -iE 'remount|read-only|I/O error'    then    mount -o remount,rw /" >&2
        fi
        return 1
    done
    return 0
}

# ── HTTP/2 ────────────────────────────────────────────────────

_nginx_http2_write() {
    mkdir -p "$(dirname "$CIPI_NGINX_HTTP2_CONF")" 2>/dev/null || return 1
    cat > "${CIPI_NGINX_HTTP2_CONF}.tmp" 2>/dev/null <<'EOF' || return 1
# Managed by Cipi — HTTP/2 for every HTTPS vhost of this server.
# Turn it off with: cipi nginx http2 off
http2 on;
EOF
    chmod 644 "${CIPI_NGINX_HTTP2_CONF}.tmp" && mv -f "${CIPI_NGINX_HTTP2_CONF}.tmp" "$CIPI_NGINX_HTTP2_CONF"
}

_nginx_http2_on() {
    parse_args "$@"
    local why out foreign
    if nginx_http2_enabled; then
        info "HTTP/2 is already on"
        return 0
    fi
    why=$(_nginx_proto_unavailable http2)
    [[ -z "$why" ]] || { error "$why"; exit 1; }
    _nginx_proto_require_patched "HTTP/2"
    if ! nginx -t >/dev/null 2>&1; then
        error "nginx configuration is already invalid — fix it first (nginx -t)"; exit 1
    fi
    _nginx_proto_writable "$(dirname "$CIPI_NGINX_HTTP2_CONF")" || exit 1
    _nginx_http2_write || { rm -f "${CIPI_NGINX_HTTP2_CONF}.tmp"; error "Could not write ${CIPI_NGINX_HTTP2_CONF}"; exit 1; }
    if ! out=$(nginx -t 2>&1); then
        # Nothing of nginx's is left unable to reload: the file goes, the rest never changed.
        rm -f "$CIPI_NGINX_HTTP2_CONF"
        error "nginx refused the configuration — nothing changed"
        _nginx_proto_reason "$out"
        foreign=$(nginx_http2_foreign 2>/dev/null | paste -sd' ' - || true)
        [[ -n "$foreign" ]] && echo "  HTTP/2 is already turned on in configuration Cipi did not write: ${foreign}" >&2
        exit 1
    fi
    systemctl reload nginx || { error "systemctl reload nginx failed"; exit 1; }
    log_action "NGINX HTTP/2: on"
    success "HTTP/2 is on — every HTTPS vhost of this server answers it"
    echo -e "  ${DIM}The apps, the panel and its API; a client that does not ask for it gets HTTP/1.1, as before.${NC}"
    _nginx_proto_patch_note "HTTP/2"
}

_nginx_http2_off() {
    parse_args "$@"
    local had foreign
    if ! nginx_http2_enabled; then
        info "HTTP/2 is already off"
    else
        _nginx_proto_writable "$(dirname "$CIPI_NGINX_HTTP2_CONF")" || exit 1
        had=$(cat "$CIPI_NGINX_HTTP2_CONF" 2>/dev/null || true)
        rm -f "$CIPI_NGINX_HTTP2_CONF"
        if ! nginx -t >/dev/null 2>&1; then
            printf '%s\n' "$had" > "$CIPI_NGINX_HTTP2_CONF"
            error "nginx refuses its configuration without the file — nothing changed (nginx -t)"; exit 1
        fi
        systemctl reload nginx || { error "systemctl reload nginx failed"; exit 1; }
        log_action "NGINX HTTP/2: off"
        success "HTTP/2 is off — HTTP/1.1 over TLS, as Cipi installs it"
        if nginx_http3_enabled; then
            echo -e "  ${DIM}HTTP/3 stays on: a visitor whose network blocks UDP now gets HTTP/1.1.${NC}"
        fi
    fi
    foreign=$(nginx_http2_foreign 2>/dev/null | paste -sd' ' - || true)
    if [[ -n "$foreign" ]]; then
        warn "HTTP/2 is still on in configuration Cipi did not write: ${foreign}"
    fi
    return 0
}

# ── HTTP/3 ────────────────────────────────────────────────────

# The socket of QUIC. Its options (reuseport: one socket per worker, without
# which a connection is served by whichever worker reads its next packet) are
# given once per address — so here, not in a vhost, which may go away. This
# block is also the one that answers a QUIC connection naming no app, and
# refuses it in the handshake: the catch-all of `cipi nginx default-server`
# is for what comes over TCP.
_nginx_http3_write() {
    mkdir -p "$(dirname "$CIPI_NGINX_HTTP3_CONF")" 2>/dev/null || return 1
    cat > "${CIPI_NGINX_HTTP3_CONF}.tmp" 2>/dev/null <<'EOF' || return 1
# Managed by Cipi — HTTP/3 (QUIC, on 443/udp) for the apps of this server.
# Turn it off with: cipi nginx http3 off
#
# The socket and its options, given once. Every app vhost with a certificate
# has "listen 443 quic;" and answers HTTP/3 for its own names; a connection
# that names no app is refused in the handshake.
server {
    listen 443 quic reuseport default_server;
    listen [::]:443 quic reuseport default_server;
    server_name _;
    ssl_reject_handshake on;
    access_log off;
    return 444;
}
EOF
    chmod 644 "${CIPI_NGINX_HTTP3_CONF}.tmp" && mv -f "${CIPI_NGINX_HTTP3_CONF}.tmp" "$CIPI_NGINX_HTTP3_CONF"
}

# The vhost of each app, one path per line.
_nginx_app_vhosts() {
    local a
    while IFS= read -r a; do
        [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
        [[ -f "${CIPI_NGINX_SITES}/${a}" ]] && echo "${CIPI_NGINX_SITES}/${a}"
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]?' 2>/dev/null || true)
    # The balancers' vhosts are Cipi's too (lb-<name>): HTTP/3 and the PROXY
    # protocol's port are written into them as into an app's.
    [[ -f "${CIPI_CONFIG}/balancers.json" ]] || return 0
    while IFS= read -r a; do
        [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
        [[ -f "${CIPI_NGINX_SITES}/lb-${a}" ]] && echo "${CIPI_NGINX_SITES}/lb-${a}"
    done < <(vault_read balancers.json 2>/dev/null | jq -r 'to_entries[]? | select(.value.mode == "http") | .key' 2>/dev/null || true)
    return 0
}

# "<n> <m> <names>": app vhosts on HTTPS, how many of them answer HTTP/3, and
# the apps that are on HTTPS without it.
_nginx_http3_vhosts() {
    local f https=0 h3=0 without=""
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        grep -qE '^[[:space:]]*listen[[:space:]]+443[[:space:]]+ssl' "$f" 2>/dev/null || continue
        https=$((https + 1))
        if grep -q '^    listen 443 quic;$' "$f" 2>/dev/null; then
            h3=$((h3 + 1))
        else
            without+="${without:+ }$(basename "$f")"
        fi
    done < <(_nginx_app_vhosts)
    echo "${https} ${h3} ${without}"
}

# 443/udp in the firewall: open (to everyone), closed, or no-firewall when UFW
# is not installed or not active — nothing on this server filters the port then.
_nginx_http3_udp_state() {
    local st
    command -v ufw >/dev/null 2>&1 || { echo "no-firewall"; return 0; }
    st=$(ufw status 2>/dev/null) || st=""
    grep -q '^Status: active' <<< "$st" || { echo "no-firewall"; return 0; }
    # shellcheck source=/dev/null
    declare -f _firewall_rules_tsv >/dev/null 2>&1 || source "${CIPI_LIB}/firewall.sh"
    if _firewall_rules_tsv | awk -F'\t' '
        $2 == "allow" && ($3 == "udp" || $3 == "any") && $4 == "443" && ($7 == "0.0.0.0/0" || $7 == "::/0") && $10 == "in" { open = 1 }
        END { exit !open }'; then
        echo "open"
    else
        echo "closed"
    fi
}

# True when nginx listens on 443/udp. `nginx -t` opens no socket: a port
# another program holds is found only by the reload, which then keeps the
# configuration it had and says so in its error log alone.
_nginx_http3_listening() {
    local i out
    command -v ss >/dev/null 2>&1 || return 0
    for (( i = 0; i < ${_NGINX_QUIC_WAIT:-5}; i++ )); do
        out=$(ss -Hulnp 'sport = :443' 2>/dev/null) || out=""
        # Root is told whose socket it is: nginx's, or the port is another program's.
        if [[ -n "$out" && ( "$out" != *"users:("* || "$out" == *'"nginx"'* ) ]]; then return 0; fi
        sleep 1
    done
    return 1
}

# Copies of what `http3 on|off` is about to change, and the way back.
_nginx_http3_save() {   # <dir>
    local dir="$1" f
    mkdir -p "${dir}/sites" || return 1
    if [[ -f "$CIPI_NGINX_HTTP3_CONF" ]]; then cp -p "$CIPI_NGINX_HTTP3_CONF" "${dir}/conf" || return 1; fi
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        cp -p "$f" "${dir}/sites/$(basename "$f")" || return 1
    done < <(_nginx_app_vhosts)
    return 0
}

_nginx_http3_restore() {   # <dir>
    local dir="$1" f
    if [[ -f "${dir}/conf" ]]; then cp -p "${dir}/conf" "$CIPI_NGINX_HTTP3_CONF"; else rm -f "$CIPI_NGINX_HTTP3_CONF"; fi
    for f in "${dir}/sites/"*; do
        [[ -f "$f" ]] || continue
        cp -p "$f" "${CIPI_NGINX_SITES}/$(basename "$f")" || true
    done
    return 0
}

_nginx_http3_on() {
    parse_args "$@"
    local why out foreign was=off bak f https h3 without udp holders
    nginx_http3_enabled && was=on
    why=$(_nginx_proto_unavailable http3)
    [[ -z "$why" ]] || { error "$why"; exit 1; }
    _nginx_proto_require_patched "HTTP/3"
    if ! nginx -t >/dev/null 2>&1; then
        error "nginx configuration is already invalid — fix it first (nginx -t)"; exit 1
    fi
    foreign=$(nginx_http3_foreign 2>/dev/null | paste -sd' ' - || true)
    if [[ -n "$foreign" ]]; then
        error "nginx already listens for QUIC in configuration Cipi did not write: ${foreign}"
        echo "  443/udp takes its options from one place: remove those lines first, or keep them and leave this off." >&2
        exit 1
    fi

    _nginx_proto_writable "$(dirname "$CIPI_NGINX_HTTP3_CONF")" "$CIPI_NGINX_SITES" || exit 1
    bak=$(mktemp -d) || { error "mktemp failed"; exit 1; }
    _nginx_http3_save "$bak" || { rm -rf "${bak:?}"; error "Could not copy the vhosts aside — nothing changed"; exit 1; }
    if ! _nginx_http3_write; then
        rm -f "${CIPI_NGINX_HTTP3_CONF}.tmp"; rm -rf "${bak:?}"
        error "Could not write ${CIPI_NGINX_HTTP3_CONF}"; exit 1
    fi
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        nginx_vhost_http3 "$f" on || warn "Could not write ${f} — it stays without HTTP/3"
    done < <(_nginx_app_vhosts)
    # A name under a wildcard that now answers QUIC, whose own vhost does not
    # (the panel's, one not written by Cipi), is held there (lib/common.sh).
    nginx_wildcard_guard_sync

    if ! out=$(nginx -t 2>&1); then
        _nginx_http3_restore "$bak"; rm -rf "${bak:?}"; nginx_wildcard_guard_sync
        error "nginx refused the configuration — nothing changed"
        _nginx_proto_reason "$out"
        exit 1
    fi
    if ! systemctl reload nginx; then
        _nginx_http3_restore "$bak"; rm -rf "${bak:?}"; nginx_wildcard_guard_sync
        error "systemctl reload nginx failed — the files are back as they were"; exit 1
    fi
    if ! _nginx_http3_listening; then
        _nginx_http3_restore "$bak"; rm -rf "${bak:?}"; nginx_wildcard_guard_sync
        nginx -t >/dev/null 2>&1 && systemctl reload nginx 2>/dev/null || true
        error "nginx did not open 443/udp — nothing changed"
        echo "  Another program may hold the port (ss -ulnp | grep ':443 '); nginx says why in /var/log/nginx/error.log." >&2
        exit 1
    fi
    rm -rf "${bak:?}"

    # The port: open to everyone, unless a Zero Trust lock keeps 80/443 closed.
    holders=$(http_lock_holders | paste -sd' ' - || true)
    if [[ -z "$holders" ]]; then nginx_http3_ufw_open; else nginx_http3_ufw_close; fi
    udp=$(_nginx_http3_udp_state)
    read -r https h3 without <<< "$(_nginx_http3_vhosts)"

    log_action "NGINX HTTP/3: on (${h3} of ${https} HTTPS app vhosts)"
    if [[ "$was" == "on" ]]; then
        success "HTTP/3 was already on — vhosts and firewall checked (${h3} app vhost(s) answer it)"
    else
        success "HTTP/3 is on — ${h3} app vhost(s) answer it on 443/udp"
    fi
    if [[ "${https:-0}" -eq 0 ]]; then
        echo -e "  ${DIM}No app has a certificate yet: each one answers HTTP/3 from the moment it gets one (cipi ssl install <app>).${NC}"
    fi
    if [[ -n "$without" ]]; then
        warn "On HTTPS, and left without HTTP/3 (their vhost is not as Cipi writes it): ${without}"
    fi
    case "$udp" in
        open) echo -e "  ${DIM}443/udp is open in the firewall. A firewall in front of this server (the provider's) has to let it through too.${NC}" ;;
        no-firewall) warn "UFW is not active: nothing on this server filters 443/udp. A firewall in front of it (the provider's) has to let it through." ;;
        *)
            if [[ -n "$holders" ]]; then
                warn "443/udp stays closed to the world: Zero Trust keeps 80/443 (${holders// / and }) — it opens with them at the unlock"
            else
                warn "443/udp is not open in the firewall (cipi firewall status)"
            fi ;;
    esac
    if ! nginx_http2_enabled; then
        echo -e "  ${DIM}HTTP/2 is off: a visitor whose network blocks UDP gets HTTP/1.1 — cipi nginx http2 on gives them HTTP/2.${NC}"
    fi
    echo -e "  ${DIM}A browser's first request is over TCP: it reads Alt-Svc there, and uses HTTP/3 from the next one.${NC}"
    echo -e "  ${DIM}A domain proxied by Cloudflare gets HTTP/3 from Cloudflare's edge, on or off here. The panel and its API stay on TCP.${NC}"
    _nginx_proto_patch_note "HTTP/3"
}

_nginx_http3_off() {
    parse_args "$@"
    local bak f lines=false
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        if grep -q '^    listen 443 quic;$' "$f" 2>/dev/null; then lines=true; break; fi
    done < <(_nginx_app_vhosts)
    if ! nginx_http3_enabled && [[ "$lines" == false ]]; then
        info "HTTP/3 is already off"
        return 0
    fi

    _nginx_proto_writable "$(dirname "$CIPI_NGINX_HTTP3_CONF")" "$CIPI_NGINX_SITES" || exit 1
    bak=$(mktemp -d) || { error "mktemp failed"; exit 1; }
    _nginx_http3_save "$bak" || { rm -rf "${bak:?}"; error "Could not copy the vhosts aside — nothing changed"; exit 1; }
    rm -f "$CIPI_NGINX_HTTP3_CONF"
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        nginx_vhost_http3 "$f" off || warn "Could not write ${f}"
    done < <(_nginx_app_vhosts)
    # The guard's QUIC lines go with the socket (lib/common.sh).
    nginx_wildcard_guard_sync
    if ! nginx -t >/dev/null 2>&1; then
        _nginx_http3_restore "$bak"; rm -rf "${bak:?}"; nginx_wildcard_guard_sync
        error "nginx refuses its configuration without HTTP/3 — nothing changed (nginx -t)"; exit 1
    fi
    if ! systemctl reload nginx; then
        _nginx_http3_restore "$bak"; rm -rf "${bak:?}"; nginx_wildcard_guard_sync
        error "systemctl reload nginx failed — the files are back as they were"; exit 1
    fi
    rm -rf "${bak:?}"
    nginx_http3_ufw_close
    log_action "NGINX HTTP/3: off"
    success "HTTP/3 is off — 443/udp is closed, the apps answer over TCP"
    echo -e "  ${DIM}A browser that remembers HTTP/3 (for a day at most) finds the port closed and goes on over TCP.${NC}"
}

# ── status ────────────────────────────────────────────────────

# Both, as JSON: `protocols` in `cipi firewall status --json` (the panel's
# Firewall tab), and each half in `cipi nginx http2|http3 status --json`.
#   available, reason   whether this nginx can do it, and why not
#   elsewhere           config files Cipi did not write that turn it on
#   http3.https_vhosts  app vhosts on HTTPS; http3.vhosts: those that answer
#                       HTTP/3; http3.without: the apps of the difference
#   http3.udp           443/udp in the firewall: open, closed, no-firewall
#   http3.held_by       who keeps 80/443 — and 443/udp with them — closed to
#                       the world: cloudflare, tailscale, netbird
#   nginx               its version, where it stands (patched, vulnerable,
#                       distro), the floor, and autoupdate: whether it gets
#                       its patch releases every night (cipi autoupdate)
_nginx_protocols_json() {
    local why2 why3 else2 else3 https=0 h3=0 without="" udp held state ver
    why2=$(_nginx_proto_unavailable http2 2>/dev/null) || why2=""
    why3=$(_nginx_proto_unavailable http3 2>/dev/null) || why3=""
    else2=$(nginx_http2_foreign 2>/dev/null | jq -R -s -c 'split("\n") | map(select(length > 0))' 2>/dev/null) || else2=""
    else3=$(nginx_http3_foreign 2>/dev/null | jq -R -s -c 'split("\n") | map(select(length > 0))' 2>/dev/null) || else3=""
    held=$(http_lock_holders 2>/dev/null | jq -R -s -c 'split("\n") | map(select(length > 0))' 2>/dev/null) || held=""
    [[ -n "$else2" ]] || else2='[]'
    [[ -n "$else3" ]] || else3='[]'
    [[ -n "$held" ]] || held='[]'
    read -r https h3 without <<< "$(_nginx_http3_vhosts)"
    udp=$(_nginx_http3_udp_state 2>/dev/null) || udp="closed"
    read -r state ver <<< "$(nginx_security_state)"
    jq -n -c \
        --argjson nightly "$(_nginx_proto_nightly && echo true || echo false)" \
        --argjson on2 "$(nginx_http2_enabled && echo true || echo false)" \
        --argjson on3 "$(nginx_http3_enabled && echo true || echo false)" \
        --arg why2 "$why2" --arg why3 "$why3" --argjson else2 "$else2" --argjson else3 "$else3" \
        --argjson https "${https:-0}" --argjson h3 "${h3:-0}" --arg without "$without" \
        --arg udp "$udp" --argjson held "$held" --arg state "$state" --arg ver "$ver" --arg floor "$(nginx_security_floor)" '
        { nginx: { version: (if $ver == "-" or $ver == "" then null else $ver end), security: $state, floor: $floor,
                   autoupdate: $nightly },
          http2: { enabled: $on2, available: ($why2 == ""), reason: (if $why2 == "" then null else $why2 end),
                   elsewhere: $else2 },
          http3: { enabled: $on3, available: ($why3 == ""), reason: (if $why3 == "" then null else $why3 end),
                   elsewhere: $else3, https_vhosts: $https, vhosts: $h3,
                   without: ($without | split(" ") | map(select(length > 0))),
                   udp: $udp, held_by: $held } }'
}

_nginx_protocol_status() {
    local proto="$1"; shift
    parse_args "$@"
    local s
    s=$(_nginx_protocols_json)
    if [[ "${ARG_json:-}" == "true" ]]; then
        jq --arg p "$proto" '.[$p] + {nginx: .nginx}' <<< "$s"
        return 0
    fi
    echo -e "\n${BOLD}nginx — $([[ "$proto" == "http3" ]] && echo "HTTP/3" || echo "HTTP/2")${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    if [[ "$proto" == "http2" ]]; then
        if nginx_http2_enabled; then
            printf "  %-14s %b\n" "HTTP/2" "${GREEN}on${NC} — every HTTPS vhost of this server"
            printf "  %-14s %s\n" "File" "$CIPI_NGINX_HTTP2_CONF"
        else
            printf "  %-14s %b\n" "HTTP/2" "${DIM}off${NC} — HTTP/1.1 over TLS"
        fi
        jq -r '.http2.elsewhere[] | "  Also on in     \(.)  (not written by Cipi)"' <<< "$s"
        if ! nginx_http2_enabled; then
            if [[ "$(jq -r '.http2.available' <<< "$s")" == "true" ]]; then
                echo -e "\n  ${DIM}Turn it on with:${NC} ${CYAN}cipi nginx http2 on${NC}"
            else
                echo -e "\n  ${YELLOW}$(jq -r '.http2.reason' <<< "$s")${NC}"
            fi
        fi
    else
        if nginx_http3_enabled; then
            printf "  %-14s %b\n" "HTTP/3" "${GREEN}on${NC} — $(jq -r '"\(.http3.vhosts) of \(.http3.https_vhosts)"' <<< "$s") app vhost(s) on HTTPS answer it"
            jq -r 'if (.http3.without | length) > 0 then "  Without it     \(.http3.without | join(" "))  (vhost not as Cipi writes it)" else empty end' <<< "$s"
            printf "  %-14s %s\n" "443/udp" "$(jq -r '
                def lab: if . == "cloudflare" then "Cloudflare" elif . == "tailscale" then "Tailscale" elif . == "netbird" then "NetBird" else . end;
                if .http3.udp == "open" then "open in the firewall"
                elif .http3.udp == "no-firewall" then "UFW is not active — nothing filters it on this server"
                elif (.http3.held_by | length) > 0 then "closed — Zero Trust keeps 80/443 (\([.http3.held_by[] | lab] | join(" + ")))"
                else "CLOSED in the firewall — HTTP/3 cannot be reached" end' <<< "$s")"
            printf "  %-14s %s\n" "HTTP/2" "$(nginx_http2_enabled && echo "on — what a visitor without UDP gets" || echo "off — a visitor without UDP gets HTTP/1.1 (cipi nginx http2 on)")"
            printf "  %-14s %s\n" "File" "$CIPI_NGINX_HTTP3_CONF"
        else
            printf "  %-14s %b\n" "HTTP/3" "${DIM}off${NC} — the apps answer over TCP only"
        fi
        jq -r '.http3.elsewhere[] | "  QUIC also in   \(.)  (not written by Cipi)"' <<< "$s"
        if ! nginx_http3_enabled; then
            if [[ "$(jq -r '.http3.available' <<< "$s")" == "true" ]]; then
                echo -e "\n  ${DIM}Turn it on with:${NC} ${CYAN}cipi nginx http3 on${NC}"
            else
                echo -e "\n  ${YELLOW}$(jq -r '.http3.reason' <<< "$s")${NC}"
            fi
        fi
    fi
    echo ""
}

# ── An app's own nginx directives ─────────────────────────────
#   cipi nginx show <app> [--json]
#   cipi nginx edit <app>                      in $EDITOR, at a terminal
#   cipi nginx set <app> --file=<path>         (- for stdin)
#   cipi nginx set <app> --content-b64=<…>     what the API sends
#   cipi nginx reset <app>
#
# The vhost of an app is Cipi's: it is written again at every alias, SSL,
# PHP, basic auth or routing change, so an edit of /etc/nginx/sites-available
# does not last. What lasts is this: directives kept in apps.json and included
# in the app's server block (lib/app.sh, nginx_custom_render) — headers,
# caching, limits, rewrites, locations of your own. A location Cipi already
# defines cannot be defined twice: nginx says so, and nothing changes.
#
# Every change is tested with `nginx -t` before nginx reloads; refused, the
# app's settings and its vhost go back to what they were and nginx's reason
# is shown. From the API (SUDO_USER=www-data) only the directives in
# lib/nginx-lint.sh are taken: the whole language would make a token root.

[[ -z "${_NGINX_CUSTOM_MAX:-}" ]] && readonly _NGINX_CUSTOM_MAX=32768

_nginx_custom_from_api() { [[ "${SUDO_USER:-}" == "www-data" ]]; }

_nginx_custom_require() {
    local app="${1:-}" what="$2"
    [[ -n "$app" && "$app" != --* ]] || { error "Usage: cipi nginx ${what}"; exit 1; }
    declare -f _create_nginx_vhost >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
    app_exists "$app" || { error "App '${app}' not found"; exit 1; }
}

# _nginx_custom_lint <app> < text — the API's subset (lib/nginx-lint.sh).
declare -f _nginx_custom_lint >/dev/null 2>&1 || source "${CIPI_LIB}/nginx-lint.sh"

# nginx's own words about the app's file, without the path: "line 3: unknown directive "foo"".
_nginx_custom_reason() {
    local file="$1" out="$2"
    printf '%s\n' "$out" | grep -F "$file" | head -5 \
        | sed -e 's/^nginx: \[[a-z]*\] //' -e "s#^\\(.*\\) in ${file}:\\([0-9][0-9]*\\)\$#line \\2: \\1#" -e "s#${file}#the app's directives#g" \
        | tr -d '\000-\010\013-\037\177' | cut -c1-300
}

# Save the text (empty: none) as the app's directives and reload nginx with
# them. Refused by nginx: everything back as it was, 1.
_nginx_custom_apply() {
    local app="$1" text="$2" before out file reason
    declare -f _routes_app_json >/dev/null 2>&1 || source "${CIPI_LIB}/routes.sh"
    _routes_preflight || return 1
    before=$(_routes_app_json "$app")
    file=$(_nginx_custom_file "$app")
    if [[ -z "${text//[[:space:]]/}" ]]; then
        app_unset "$app" nginx_custom
    else
        app_set "$app" nginx_custom "$(printf '%s' "$text" | base64 -w0)"
    fi
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    if out=$(nginx -t 2>&1); then
        systemctl reload nginx || { error "systemctl reload nginx failed"; return 1; }
        [[ "$(app_get "$app" suspended)" == "true" ]] && \
            warn "'${app}' is suspended — the directives are saved and take effect on: cipi app unsuspend ${app}"
        return 0
    fi
    error "nginx refused the directives — nothing changed"
    reason=$(_nginx_custom_reason "$file" "$out")
    [[ -n "$reason" ]] && printf '%s\n' "$reason" | sed 's/^/  /' >&2
    app_save "$app" "$before" || true
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    nginx -t >/dev/null 2>&1 || warn "nginx -t still fails after putting the vhost back — run: nginx -t"
    return 1
}

# Checks that do not need nginx: size, control characters, and from the API
# (or with --strict) the allowed subset. Problems on stderr, 1.
_nginx_custom_check() {
    local app="$1" text="$2" problems
    if (( $(printf '%s' "$text" | wc -c) > _NGINX_CUSTOM_MAX )); then
        error "The directives are too long ($(( _NGINX_CUSTOM_MAX / 1024 )) KB at most)"; return 1
    fi
    if printf '%s' "$text" | LC_ALL=C grep -q $'[\x01-\x08\x0b\x0c\x0e-\x1f\x7f]'; then
        error "The directives hold a control character"; return 1
    fi
    if _nginx_custom_from_api || [[ "${ARG_strict:-}" == "true" ]]; then
        if ! problems=$(printf '%s' "$text" | _nginx_custom_lint "$app"); then
            error "Not accepted from the API — the whole nginx language is for 'cipi nginx edit ${app}' at the server"
            printf '%s\n' "$problems" | sed 's/^/  /' >&2
            return 1
        fi
    fi
}

nginx_custom_show() {
    local app="${1:-}"; _nginx_custom_require "$app" "show <app> [--json]"; shift
    parse_args "$@"
    local text file active=false
    text=$(nginx_custom_get "$app"; printf x); text="${text%x}"
    file=$(_nginx_custom_file "$app")
    [[ -s "$file" ]] && grep -qF "include ${file};" "/etc/nginx/sites-available/${app}" 2>/dev/null && active=true
    if [[ "${ARG_json:-}" == "true" ]]; then
        jq -n --arg app "$app" --arg config "$text" --arg file "$file" --argjson active "$active" \
              --argjson max "$_NGINX_CUSTOM_MAX" \
              --argjson suspended "$([[ "$(app_get "$app" suspended)" == "true" ]] && echo true || echo false)" \
              '{app: $app, config: $config, bytes: ($config | utf8bytelength), max_bytes: $max, file: $file, active: $active, suspended: $suspended}'
        return 0
    fi
    echo -e "\n${BOLD}nginx — ${app}${NC} ${DIM}(${file})${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    if [[ -z "${text//[[:space:]]/}" ]]; then
        echo -e "  ${DIM}No directives of its own — add them with: cipi nginx edit ${app}${NC}\n"
        return 0
    fi
    printf '%s\n' "${text%$'\n'}"
    [[ "$active" == "true" ]] || echo -e "\n  ${YELLOW}Saved, not in the vhost right now${NC} ${DIM}(suspended app?)${NC}"
    echo ""
}

nginx_custom_set() {
    local app="${1:-}"; _nginx_custom_require "$app" "set <app> --file=<path|-> | --content-b64=<base64>"; shift
    unset ARG_file ARG_content_b64 ARG_strict
    parse_args "$@"
    local text
    if [[ -n "${ARG_content_b64+x}" ]]; then
        [[ "${ARG_content_b64}" =~ ^[A-Za-z0-9+/=]*$ ]] || { error "--content-b64 is not base64"; exit 1; }
        text=$(printf '%s' "${ARG_content_b64}" | base64 -d 2>/dev/null; printf x) || { error "--content-b64 is not base64"; exit 1; }
        text="${text%x}"
    elif [[ -n "${ARG_file:-}" ]]; then
        _nginx_custom_from_api && { error "--file is for the terminal — the API sends --content-b64"; exit 1; }
        if [[ "${ARG_file}" == "-" ]]; then
            text=$(head -c $(( _NGINX_CUSTOM_MAX + 1 )); printf x)
        else
            [[ -f "${ARG_file}" && -r "${ARG_file}" ]] || { error "Cannot read ${ARG_file}"; exit 1; }
            text=$(head -c $(( _NGINX_CUSTOM_MAX + 1 )) -- "${ARG_file}"; printf x)
        fi
        text="${text%x}"
    else
        error "Usage: cipi nginx set <app> --file=<path|-> | --content-b64=<base64>"; exit 1
    fi
    text="${text//$'\r'/}"
    _nginx_custom_check "$app" "$text" || exit 1
    local current
    current=$(nginx_custom_get "$app"; printf x); current="${current%x}"
    if [[ "$text" == "$current" ]]; then
        info "No change: these are already the directives of '${app}'"
        return 0
    fi
    _nginx_custom_apply "$app" "$text" || exit 1
    if [[ -z "${text//[[:space:]]/}" ]]; then
        success "Directives of '${app}' removed"
        log_action "NGINX CUSTOM RESET: ${app}"
    else
        success "Directives of '${app}' saved and live ($(printf '%s' "$text" | wc -c) bytes)"
        log_action "NGINX CUSTOM SET: ${app}"
    fi
}

nginx_custom_reset() {
    local app="${1:-}"; _nginx_custom_require "$app" "reset <app>"; shift
    if [[ -z "$(app_get "$app" nginx_custom)" ]]; then
        info "'${app}' has no directives of its own"
        return 0
    fi
    _nginx_custom_apply "$app" "" || exit 1
    success "Directives of '${app}' removed"
    log_action "NGINX CUSTOM RESET: ${app}"
}

_nginx_edit_as() {   # <user, or empty: as we are> <command> [args…]
    local who="$1"; shift
    if [[ -n "$who" ]]; then app_as "$who" "$@"; else "$@"; fi
}

nginx_custom_edit() {
    local app="${1:-}"; _nginx_custom_require "$app" "edit <app>"
    _nginx_custom_from_api && { error "cipi nginx edit is for a terminal — the API uses: cipi nginx set"; exit 1; }
    [[ -t 0 && -t 1 ]] || { error "cipi nginx edit needs a terminal — in a script: cipi nginx set ${app} --file=<path>"; exit 1; }
    # The editor runs as the user who typed the command, on a file of theirs —
    # what sudoedit does: $EDITOR is a program of their choice, not root's.
    local tmp text current who="${SUDO_USER:-}"
    [[ "${EUID:-$(id -u)}" -eq 0 && "$who" != "root" ]] && id "$who" &>/dev/null || who=""
    cipi_editor_pick
    current=$(nginx_custom_get "$app"; printf x); current="${current%x}"
    tmp=$(mktemp /tmp/cipi-nginx-XXXXXX.conf) || { error "mktemp failed"; exit 1; }
    chmod 600 "$tmp"
    if [[ -n "${current//[[:space:]]/}" ]]; then
        printf '%s\n' "${current%$'\n'}" > "$tmp"
    else
        cat > "$tmp" <<'TEMPLATE'
# nginx directives of this app — included in its server block.
# Lines starting with # are comments. Save an empty file to have none.
#
# client_max_body_size 512M;
# location ^~ /downloads/ {
#     add_header Cache-Control "public, max-age=31536000, immutable";
# }
TEMPLATE
    fi
    [[ -z "$who" ]] || chown "$who" "$tmp"
    while true; do
        _nginx_edit_as "$who" "${CIPI_EDITOR[@]}" "$tmp" || { rm -f "$tmp"; error "The editor exited with an error — nothing changed"; exit 1; }
        text=$(_nginx_edit_as "$who" cat "$tmp" < /dev/null; printf x); text="${text%x}"; text="${text//$'\r'/}"
        # Only comments and blank lines: nothing to include.
        grep -qvE '^[[:space:]]*(#.*)?$' <<< "$text" || text=""
        if [[ "${text%$'\n'}" == "${current%$'\n'}" ]]; then
            rm -f "$tmp"; info "No change"; return 0
        fi
        if _nginx_custom_check "$app" "$text" && _nginx_custom_apply "$app" "$text"; then
            rm -f "$tmp"
            if [[ -z "$text" ]]; then success "Directives of '${app}' removed"; log_action "NGINX CUSTOM RESET: ${app}"
            else success "Directives of '${app}' saved and live"; log_action "NGINX CUSTOM SET: ${app}"; fi
            return 0
        fi
        confirm_yes "Open the editor again?" || { rm -f "$tmp"; warn "Nothing changed"; exit 1; }
    done
}
