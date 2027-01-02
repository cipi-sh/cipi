#!/bin/bash
#############################################
# Cipi — a server, or an app, into Cipi for desktop (cipi link)
#
#   cipi link server                 how to reach this server: SSH as cipi, root,
#                                    the databases, Valkey, Meilisearch
#                                    [--api [--expires=YYYY-MM-DD]] [--json]
#   cipi link app <app>              how to reach an app: SSH as its user, its database
#                                    [--reset-ssh-password] [--json]
#
# It prints two things: a link, and the code that opens it. The link is
# pasted in Cipi for desktop (or clicked: the app answers cipi://), which asks
# for the code, shows what is inside and saves it in its vault.
#
# The link holds passwords, so it is encrypted, and the code is never in it:
# found in a chat or in a browser's history, the link alone opens nothing. It
# can be tried offline for ever, so the code is Cipi's own (125 random bits)
# and there is no way to choose one.
#
# It does not expire, and does not pretend to: who has both halves has the
# passwords, until they are changed. An expiry date inside would be a rule
# for the honest reader only. The API token of --api is the exception: the
# server itself refuses it after --expires.
#
# No private key is ever in it: where SSH takes a key, the link says so, and
# the person chooses theirs on their own computer.
#
# The format, version 1. Changing any of it is a version 2:
#   cipi://link/1/<base64url, no padding, of: salt 16 | nonce 12 | data | tag 16>
#   key   HKDF-SHA256(code, salt, info "cipi link 1", 32 bytes). The code is
#         25 characters of Crockford's Base32; spaces, hyphens and case do not
#         count, O is 0, I and L are 1
#   data  AES-256-GCM of the JSON of _link_server / _link_app, UTF-8, with
#         "cipi://link/1/" as additional data
# tests/fixtures/desktop-link.json has one, with its code and what is inside.
#############################################

declare -f credentials_card >/dev/null 2>&1 || source "${CIPI_LIB}/credentials.sh"

# JSON on stdin → the link and the code, a line each. PHP is on every server
# and has both halves of it; openssl(1) has no authenticated encryption, and
# would take the key on its command line, where every user of the server sees it.
_link_seal() {
    # shellcheck disable=SC2016
    php -r '
        $json = stream_get_contents(STDIN);
        if (json_decode($json) === null) { exit(1); }
        $alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
        $code = "";
        for ($i = 0; $i < 25; $i++) { $code .= $alphabet[random_int(0, 31)]; }
        $salt = random_bytes(16); $nonce = random_bytes(12); $prefix = "cipi://link/1/";
        $key = hash_hkdf("sha256", $code, 32, "cipi link 1", $salt);
        $data = openssl_encrypt($json, "aes-256-gcm", $key, OPENSSL_RAW_DATA, $nonce, $tag, $prefix, 16);
        if ($data === false || strlen($tag) !== 16) { exit(1); }
        echo $prefix, rtrim(strtr(base64_encode($salt . $nonce . $data . $tag), "+/", "-_"), "="), "\n",
            implode("-", str_split($code, 5)), "\n";
    ' 2>/dev/null
}

# The port SSH answers on, 22 when it cannot be read.
_link_ssh_port() {
    local p
    p=$(sshd -T 2>/dev/null || /usr/sbin/sshd -T 2>/dev/null || true)
    p=$(awk '$1 == "port" { print $2; exit }' <<< "$p")
    [[ "$p" =~ ^[0-9]+$ ]] || p=22
    printf '%s' "$p"
}

# One more entry of a list: <json> <list> <json of the entry>. Passwords go
# through the environment: a command line is everybody's to read.
_link_add() { A="$1" E="$3" jq -cn --arg k "$2" '(env.A | fromjson) | .[$k] += [env.E | fromjson]'; }

_link_base() {   # <kind> <name>
    jq -cn --arg kind "$1" --arg name "$2" --arg host "$(_cred_server_ip)" --arg hn "$(hostname)" \
        --arg made "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
        '{v: 1, kind: $kind, name: $name, made: $made, server: {name: $hn, host: $host}, ssh: [], databases: [], logins: [], left_out: []}'
}

# id, name, user, password (empty: it signs in with a key)
_link_ssh() {
    P="$4" jq -cn --arg id "$1" --arg name "$2" --arg user "$3" --arg host "$(_cred_server_ip)" --argjson port "$(_link_ssh_port)" \
        '{id: $id, name: $name, host: $host, port: $port, user: $user}
         + (if env.P == "" then {auth: "key"} else {auth: "password", password: env.P} end)'
}

# name, engine (mariadb|mysql|postgres|redis), host, port, user, password, database, ssh id
_link_db() {
    P="$6" jq -cn --arg name "$1" --arg e "$2" --arg h "$3" --argjson port "$4" --arg u "$5" --arg d "$7" --arg via "$8" \
        '{name: $name, engine: $e, host: $h, port: $port, user: $u, password: env.P, database: $d, via: $via}'
}

_link_login() {   # <name> <url> <user> <password> <notes>
    P="$4" jq -cn --arg name "$1" --arg url "$2" --arg u "$3" --arg notes "$5" \
        '{name: $name, url: $url, user: $u, password: env.P, notes: $notes}'
}

_link_left() { jq -cn --arg name "$1" --arg why "$2" '{name: $name, reason: $why}'; }

# Whether root of MariaDB/MySQL gets in at 127.0.0.1:3306, where a tunnel ends.
# Cipi makes root@localhost, and with skip-name-resolve that is the socket only:
# a connection that is always refused is not one to hand over.
_link_root_tcp() {   # <password>
    MYSQL_PWD="$1" timeout 10 "$(db_mysql_client)" --no-defaults --protocol=TCP -h 127.0.0.1 -P 3306 -u root -N -e 'SELECT 1' < /dev/null >/dev/null 2>&1
}

# What opens this server. The same records as `cipi credentials`, but the
# backup key: it opens archives, not a connection, and has its own command.
_link_server() {
    local j sj host v vu
    host=$(hostname)
    sj=$(vault_read server.json) || return 1
    j=$(_link_base server "$host")
    j=$(_link_add "$j" ssh "$(_link_ssh cipi "$host" cipi "")")

    v=$(jq -r '.root_password // empty' <<< "$sj")
    [[ -z "$v" ]] || j=$(_link_add "$j" logins "$(_link_login "root on ${host}" "" root "$v" "From a terminal as cipi: su root. Reset: cipi reset root-password")")

    v=$(jq -r '.db_root_password // empty' <<< "$sj")
    if [[ -n "$v" ]] && _link_root_tcp "$v"; then
        j=$(_link_add "$j" databases "$(_link_db "$(db_mysql_label) on ${host}" "$(db_mysql_flavor)" 127.0.0.1 3306 root "$v" "" cipi)")
    elif [[ -n "$v" ]]; then
        j=$(_link_add "$j" logins "$(_link_login "$(db_mysql_label) root on ${host}" "" root "$v" "From a terminal on the server: $(db_mysql_client) -u root -p. Reset: cipi reset db-password")")
        j=$(_link_add "$j" left_out "$(_link_left "$(db_mysql_label) root, as a connection" "it signs in on the server only, not through a tunnel: its password is among the logins")")
    fi
    v=$(jq -r '.db_engines.pgsql.root_password // .pgsql_root_password // empty' <<< "$sj")
    [[ -z "$v" ]] || j=$(_link_add "$j" databases "$(_link_db "PostgreSQL on ${host}" postgres 127.0.0.1 5432 postgres "$v" postgres cipi)")
    v=$(jq -r '.valkey_password // .redis_password // empty' <<< "$sj")
    vu=$(jq -r '.valkey_user // .redis_user // "default"' <<< "$sj")
    [[ -z "$v" ]] || j=$(_link_add "$j" databases "$(_link_db "Valkey on ${host}" redis 127.0.0.1 6379 "$vu" "$v" 0 cipi)")

    if [[ -f "${CIPI_CONFIG}/search.json" ]]; then
        sj=$(vault_read search.json 2>/dev/null) || sj="{}"
        v=$(jq -r '.master_key // empty' <<< "$sj")
        [[ -z "$v" ]] || j=$(_link_add "$j" logins "$(_link_login "Meilisearch on ${host}" "$(jq -r '"http://\(.host // "127.0.0.1"):\(.port // 7700)"' <<< "$sj")" "" "$v" "The master key. It answers on the server only")")
    fi
    printf '%s\n' "$j"
}

# The parts of scheme://user:password@host:port/name, decoded, NUL between them.
_link_url_parts() {
    # shellcheck disable=SC2016
    php -r '
        $u = parse_url(trim(stream_get_contents(STDIN)));
        if (!is_array($u)) { exit(1); }
        foreach (["user", "pass", "host", "port", "path"] as $k) {
            $v = (string) ($u[$k] ?? "");
            echo str_replace("\0", "", in_array($k, ["port", "host"], true) ? $v : rawurldecode($k === "path" ? ltrim($v, "/") : $v)), "\0";
        }' 2>/dev/null
}

# What opens an app: its user, and the database its .env names — that file is
# the only place the password is in. Of the other databases Cipi keeps none:
# the one made with a new app comes as <name> <engine> <password>.
_link_app() {   # <app> [SSH password, when it is known] [<name> <engine> <password>]
    local app="$1" pass="${2:-}" new="${3:-}" new_engine="${4:-}" new_pass="${5:-}"
    local j text d at engine host port name user="" dbpass="" url="" fixed
    # shellcheck source=/dev/null
    declare -f app_db_json >/dev/null 2>&1 || source "${CIPI_LIB}/app-db.sh"
    j=$(_link_base app "$app")
    j=$(jq -c --arg d "$(app_get "$app" domain)" --arg e "$(app_get "$app" env)" '.domain = $d | .environment = $e' <<< "$j")
    j=$(_link_add "$j" ssh "$(_link_ssh app "${app} on $(hostname)" "$app" "$pass")")

    text=$(app_read "$app" "/home/${app}/shared/.env" 2>/dev/null || true)
    d=$(app_db_json "$app")
    at=$(jq -r '.at' <<< "$d"); engine=$(jq -r '.engine // ""' <<< "$d"); host=$(jq -r '.host // "127.0.0.1"' <<< "$d")
    port=$(jq -r '.port // ""' <<< "$d"); name=$(jq -r '.name // ""' <<< "$d")
    case "$at" in
        sqlite) j=$(_link_add "$j" left_out "$(_link_left "SQLite" "a file of the app, not a server: $(jq -r '.file' <<< "$d")")") ;;
        local|external)
            case "$(shared_kind_of_app "$app")" in
                laravel)   url=$(_app_db_env_get "$text" DB_URL) ;;
                wordpress) ;;
                *)         url=$(_app_db_env_get "$text" DATABASE_URL) ;;
            esac
            if [[ "$url" == *"://"* ]]; then
                { IFS= read -r -d '' user; IFS= read -r -d '' dbpass; IFS= read -r -d '' host; IFS= read -r -d '' port; IFS= read -r -d '' name; } \
                    < <(printf '%s' "$url" | _link_url_parts) || true
            else
                user=$(_app_db_env_get "$text" DB_USERNAME); [[ -n "$user" ]] || user=$(_app_db_env_get "$text" DB_USER)
                dbpass=$(_app_db_env_get "$text" DB_PASSWORD)
            fi
            [[ -n "$host" && "$host" != localhost ]] || host=127.0.0.1
            fixed=""
            case "$engine" in
                pgsql)   fixed=postgres; [[ "$port" =~ ^[0-9]{1,5}$ ]] || port=5432 ;;
                mariadb) fixed=$([[ "$at" == local ]] && db_mysql_flavor || echo mysql); [[ "$port" =~ ^[0-9]{1,5}$ ]] || port=3306 ;;
            esac
            if [[ -n "$fixed" && -n "$user" && -n "$dbpass" ]]; then
                j=$(_link_add "$j" databases "$(_link_db "${name:-$app} on $(hostname)" "$fixed" "$host" "$((10#$port))" "$user" "$dbpass" "$name" app)")
            else
                j=$(_link_add "$j" left_out "$(_link_left "${name:-the database}" "its login could not be read in the .env of the app")")
            fi ;;
    esac

    if [[ -n "$new" && -n "$new_pass" ]] && ! jq -e --arg n "$new" 'any(.databases[]; .database == $n)' <<< "$j" >/dev/null; then
        case "$new_engine" in
            pgsql) fixed=postgres; port=5432 ;;
            *)     fixed=$(db_mysql_flavor); port=3306 ;;
        esac
        j=$(_link_add "$j" databases "$(_link_db "${new} on $(hostname)" "$fixed" 127.0.0.1 "$port" "$new" "$new_pass" "$new" app)")
    fi

    # A Valkey of its own (the shared one is the server's).
    port=$(app_get "$app" valkey_port); dbpass=$(_app_db_env_get "$text" REDIS_PASSWORD)
    if [[ "$port" =~ ^[0-9]+$ && -n "$dbpass" ]]; then
        j=$(_link_add "$j" databases "$(_link_db "Valkey of ${app} on $(hostname)" redis 127.0.0.1 "$port" default "$dbpass" 0 app)")
    fi

    # The databases tied to it whose password was said once.
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        ! jq -e --arg n "$name" 'any(.databases[]; .database == $n)' <<< "$j" >/dev/null || continue
        j=$(_link_add "$j" left_out "$(_link_left "$name" "Cipi does not keep the password of this database: it is in the settings of the app")")
    done < <(vault_read apps.json | jq -r --arg a "$app" '.[$a].databases // [] | .[].name')
    printf '%s\n' "$j"
}

# The link and its code, as people read them. In two places on purpose: one
# copy of the whole block would put both halves in the same message.
link_card() {   # <json> [the flags that make it again]
    local sealed link code line
    sealed=$(_link_seal <<< "$1") || sealed=""
    link="${sealed%%$'\n'*}"; code="${sealed##*$'\n'}"
    [[ "$link" == cipi://link/1/* && ${#code} -eq 29 ]] || return 1
    echo -e "  ${BOLD}Cipi for desktop${NC}  ${DIM}paste the link there, then the code: it is all saved in its vault${NC}"
    echo ""
    echo -e "${CYAN}${link}${NC}"
    echo ""
    echo -e "  ${BOLD}Code${NC}        ${CYAN}${code}${NC}"
    echo -e "              ${DIM}Who has both has the passwords: send the code another way than the link.${NC}"
    echo -e "              ${DIM}They do not expire. A new link, later: ${NC}cipi link ${2}"
    # A name of a .env is the app's to write: no control character reaches the terminal.
    while IFS= read -r line; do
        printf '  %bNot in it%b   %s\n' "$YELLOW" "$NC" "$line"
    done < <(jq -r '.left_out[] | "\(.name): \(.reason)" | gsub("[[:cntrl:]]"; "")' <<< "$1")
}

# At the end of an installation and of a new app: on a terminal only. Without
# one the output goes to a job's log, where both halves would stay together.
link_offer() {   # server | app <app> [what _link_app takes]
    [[ -t 1 ]] || return 0
    local j
    case "$1" in
        server) j=$(_link_server) ;;
        app)    j=$(_link_app "${@:2}") ;;
    esac
    # Never what makes an installation fail.
    [[ -n "$j" ]] && link_card "$j" "$1${2:+ $2}" || echo -e "  ${DIM}Into Cipi for desktop: cipi link $1${2:+ $2}${NC}"
    echo ""
}

_link_print() {   # <json> <what it is of>
    local sealed
    if [[ "${ARG_json:-}" == "true" ]]; then
        sealed=$(_link_seal <<< "$1") && [[ "$sealed" == cipi://* ]] || { error "The link could not be encrypted: php -m must list openssl" >&2; exit 1; }
        S="$sealed" jq -n --argjson left "$(jq -c .left_out <<< "$1")" '(env.S | split("\n")) as $s | {link: $s[0], code: $s[1], left_out: $left}'
    else
        echo ""
        link_card "$1" "$2" || { error "The link could not be encrypted: php -m must list openssl"; exit 1; }
        echo ""
    fi
    log_action "DESKTOP LINK MADE: $2"
    cipi_notify \
        "Cipi link made for ${2} on $(hostname)" \
        "A link for Cipi for desktop, with the credentials of ${2}, was made with cipi link.\n\nServer: $(hostname)\nTime: $(notify_now)" \
        credentials_show
}

_link_server_command() {
    local j domain name out token
    if [[ -n "${ARG_expires:-}" ]]; then
        [[ "${ARG_api:-}" == "true" ]] || { error "--expires= is the API token's: use it with --api"; exit 1; }
        [[ "$ARG_expires" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && date -d "$ARG_expires" &>/dev/null || { error "Invalid --expires. Use YYYY-MM-DD"; exit 1; }
    fi
    j=$(_link_server) || { error "Cannot read server.json"; exit 1; }
    if [[ "${ARG_api:-}" == "true" ]]; then
        domain=$(panel_domain api) || { error "This server has no API yet: cipi api <domain>"; exit 1; }
        name="desktop-$(date -u +%Y%m%d-%H%M%S)"
        out=$("${CIPI_BIN:-/usr/local/bin/cipi}" api token create --name="$name" --full-access ${ARG_expires:+--expires="$ARG_expires"} < /dev/null 2>&1) || { error "The API token could not be made"; echo "$out" | tail -3 >&2; exit 1; }
        token=$(sed -n 's/^Token: \([^[:space:]]*\).*$/\1/p' <<< "$out" | head -1)
        [[ -n "$token" ]] || { error "The API did not answer with a token"; exit 1; }
        j=$(A="$j" T="$token" jq -cn --arg u "https://${domain}" --arg n "$name" --arg x "${ARG_expires:-}" \
            '(env.A | fromjson) | .api = {url: $u, token: env.T, name: $n, expires: (if $x == "" then null else $x end)}')
    fi
    _link_print "$j" server
    [[ -z "${token:-}" || "${ARG_json:-}" == "true" ]] || echo -e "  ${YELLOW}It has an API token with full access${NC}${ARG_expires:+, until ${ARG_expires}}. Take it back: cipi api token revoke ${name}\n"
}

_link_app_command() {   # <app>
    local app="${1:-}" pass=""
    [[ -n "$app" && "$app" != --* ]] || { error "Usage: cipi link app <app> [--reset-ssh-password] [--json]"; exit 1; }
    app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    if [[ "${ARG_reset_ssh_password:-}" == "true" ]]; then
        if id -nG "$app" 2>/dev/null | tr ' ' '\n' | grep -qx cipi-nossh; then
            error "'${app}' takes no password from outside, the server's keys only: cipi ssh apps enable ${app}"; exit 1
        fi
        pass=$(generate_password 40)
        echo "${app}:${pass}" | chpasswd || { error "The password could not be changed"; exit 1; }
        log_action "APP SSH PASSWORD RESET: $app"
        cipi_notify \
            "Cipi app SSH password reset: ${app} on $(hostname)" \
            "The SSH password for app '${app}' was regenerated.\n\nServer: $(hostname)\nApp: ${app}\nTime: $(notify_now)" \
            app_ssh_password_reset
    fi
    _link_print "$(_link_app "$app" "$pass")" "app ${app}"
    [[ -n "$pass" || "${ARG_json:-}" == "true" ]] || echo -e "  ${DIM}SSH: with a key of the server (cipi ssh list). Cipi does not keep the app's password.${NC}\n"
}

link_command() {
    local sub="${1:-}"; shift || true
    unset ARG_json ARG_api ARG_expires ARG_reset_ssh_password
    parse_args "$@"
    case "$sub" in
        server) _link_server_command ;;
        app)    _link_app_command "$@" ;;
        *) error "Usage: cipi link server [--api [--expires=YYYY-MM-DD]] | app <app> [--reset-ssh-password]  [--json]"; exit 1 ;;
    esac
}
