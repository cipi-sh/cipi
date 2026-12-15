#!/bin/bash
#############################################
# Cipi — certificate authorities of a private network
#
#   cipi ssl trust [list] [--json]                 the CAs this server trusts besides the public ones
#   cipi ssl trust add <file> [--name=NAME]        a CA of the company's own, trusted server-wide
#   cipi ssl trust add --pem-stdin [--name=NAME]   the same, on standard input (the panel)
#   cipi ssl trust remove <NAME>
#
#   cipi ssl acme [show] [--json]                  where certificates are asked for
#   cipi ssl acme set --server=<directory URL> [--eab-kid=ID --eab-hmac=KEY] [--ca=<file>]
#   cipi ssl acme remove                           back to Let's Encrypt
#
# A server the internet cannot reach — in a VPC, on premises — gets no
# certificate from Let's Encrypt over HTTP-01, and its apps, panels and Git
# server often have certificates of a CA of the company's own:
#  - `trust` puts that CA in the system's store (update-ca-certificates):
#    curl and the post-deploy health check, PHP (OpenSSL, cURL), Git,
#    Composer and certbot itself then trust what it signed. Without it a
#    deploy's health check fails on an app served with such a certificate —
#    and rolls the release back — and the panel cannot reach the API of
#    another server that has one.
#  - `acme` points every certificate Cipi asks for (apps, previews, panels,
#    the webhooks domain) at that CA's ACME server (step-ca, Vault PKI,
#    EJBCA, …) instead of Let's Encrypt: issued and renewed by certbot as
#    Let's Encrypt's are. common.sh: certbot_ca_args, certbot_ca_label.
#############################################

[[ -z "${CIPI_TRUST_DIR:-}" ]]    && readonly CIPI_TRUST_DIR="/usr/local/share/ca-certificates/cipi"
[[ -z "${CIPI_TRUST_BUNDLE:-}" ]] && readonly CIPI_TRUST_BUNDLE="/etc/ssl/certs/ca-certificates.crt"
[[ -z "${CIPI_TRUST_MAX_BYTES:-}" ]] && readonly CIPI_TRUST_MAX_BYTES=65536

# ── trust ─────────────────────────────────────────────────────

_ssl_trust() {
    local action="${1:-list}"; shift || true
    case "$action" in
        list|ls|show|--json) [[ "$action" == "--json" ]] && set -- --json "$@"; _ssl_trust_list "$@" ;;
        add)                  _ssl_trust_add "$@" ;;
        remove|rm|delete)     _ssl_trust_remove "$@" ;;
        *) error "Usage: cipi ssl trust [list] [--json] | add <file>|--pem-stdin [--name=NAME] | remove <NAME>"; exit 1 ;;
    esac
}

# A name ends up in a file name: lowercase letters, digits and -.
_ssl_trust_valid_name() { [[ "${1:-}" =~ ^[a-z0-9][a-z0-9-]{0,47}$ ]]; }

# A name from the certificate's CN (or O): "Acme Root CA 2026" → acme-root-ca-2026.
_ssl_trust_name_from() {   # <pem file>
    local cn
    cn=$(openssl x509 -in "$1" -noout -subject -nameopt multiline 2>/dev/null \
        | sed -n 's/^ *commonName *= *//p' | head -1)
    [[ -n "$cn" ]] || cn=$(openssl x509 -in "$1" -noout -subject -nameopt multiline 2>/dev/null \
        | sed -n 's/^ *organizationName *= *//p' | head -1)
    cn=$(tr '[:upper:]' '[:lower:]' <<< "$cn" | sed -e 's/[^a-z0-9]\{1,\}/-/g' -e 's/^-//' -e 's/-$//' | cut -c1-48)
    cn="${cn%-}"
    _ssl_trust_valid_name "$cn" && echo "$cn" || echo "ca-$(date +%Y%m%d%H%M%S)"
}

# Facts about a certificate, as JSON: subject, issuer, dates, CA, self-signed, SHA-256.
_ssl_trust_facts() {   # <pem file>
    local f="$1" subject issuer nb na fp ca=false self=false end
    subject=$(openssl x509 -in "$f" -noout -subject -nameopt RFC2253 2>/dev/null | sed 's/^subject=//')
    issuer=$(openssl x509 -in "$f" -noout -issuer -nameopt RFC2253 2>/dev/null | sed 's/^issuer=//')
    nb=$(openssl x509 -in "$f" -noout -startdate 2>/dev/null | cut -d= -f2)
    na=$(openssl x509 -in "$f" -noout -enddate 2>/dev/null | cut -d= -f2)
    fp=$(openssl x509 -in "$f" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2)
    openssl x509 -in "$f" -noout -text 2>/dev/null | grep -A1 'X509v3 Basic Constraints' | grep -q 'CA:TRUE' && ca=true
    [[ -n "$subject" && "$subject" == "$issuer" ]] && openssl verify -CAfile "$f" -partial_chain "$f" >/dev/null 2>&1 && self=true
    end=$(date -d "$na" +%Y-%m-%d 2>/dev/null || echo "$na")
    jq -n --arg s "$subject" --arg i "$issuer" --arg nb "$nb" --arg na "$end" --arg fp "$fp" \
        --argjson ca "$ca" --argjson self "$self" \
        '{subject: $s, issuer: $i, not_before: $nb, expires: $na, sha256: $fp, ca: $ca, self_signed: $self}'
}

_ssl_trust_list() {
    unset ARG_json
    parse_args "$@"
    local f name items="[]" facts
    shopt -s nullglob
    for f in "${CIPI_TRUST_DIR}"/*.crt; do
        name="${f##*/}"; name="${name%.crt}"
        facts=$(_ssl_trust_facts "$f") || continue
        items=$(jq -c --arg n "$name" --argjson x "$facts" '. + [{name: $n} + $x]' <<< "$items")
    done
    shopt -u nullglob
    if [[ "${ARG_json:-}" == "true" ]]; then
        jq -n --argjson a "$items" --arg b "$CIPI_TRUST_BUNDLE" '{authorities: $a, bundle: $b}'
        return 0
    fi
    echo -e "\n${BOLD}Certificate authorities trusted by this server${NC} ${DIM}(besides the public ones)${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    if [[ "$(jq 'length' <<< "$items")" == 0 ]]; then
        echo -e "  ${DIM}none — add a CA of your own: sudo cipi ssl trust add <ca.pem>${NC}\n"
        return 0
    fi
    tbl_start
    tbl_head "NAME" "SUBJECT" "EXPIRES"
    while IFS=$'\t' read -r name subject exp; do
        tbl_row "$name" "$subject" "$exp"
    done < <(jq -r '.[] | [.name, .subject, .expires] | @tsv' <<< "$items")
    tbl_print
    echo ""
}

# The certificate to trust, into <work>/ca.pem: from <file>, or from standard
# input (--pem-stdin — the panel never names a path of the server).
_ssl_trust_read() {   # <work> [file]
    local work="$1" file="${2:-}" all
    # shellcheck source=/dev/null
    declare -f _custom_cert_blocks >/dev/null 2>&1 || source "${CIPI_LIB}/custom-cert.sh"
    if [[ "${ARG_pem_stdin:-}" == "true" ]]; then
        [[ -z "$file" ]] || { error "--pem-stdin takes the certificate from standard input: not with a file"; return 1; }
        all=$(head -c "$((CIPI_TRUST_MAX_BYTES + 1))" | tr -d '\000') || all=""
        [[ ${#all} -le $CIPI_TRUST_MAX_BYTES ]] || { error "--pem-stdin: more than $((CIPI_TRUST_MAX_BYTES / 1024)) KB — a CA certificate is one or two"; return 1; }
        [[ -n "$all" ]] || { error "--pem-stdin: nothing on standard input"; return 1; }
        printf '%s\n' "$all" | _custom_cert_blocks certificate > "${work}/ca.pem"
    else
        if [[ "${SUDO_USER:-}" == "www-data" ]]; then
            error "From the panel a certificate comes on standard input (--pem-stdin), never as a path of the server"
            return 1
        fi
        [[ -n "$file" && -f "$file" && -r "$file" ]] || { error "Usage: cipi ssl trust add <file>|--pem-stdin [--name=NAME]   (a PEM certificate of the CA)"; return 1; }
        [[ "$(stat -c %s "$file" 2>/dev/null || echo 0)" -le $CIPI_TRUST_MAX_BYTES ]] \
            || { error "${file} is more than $((CIPI_TRUST_MAX_BYTES / 1024)) KB: not a CA certificate"; return 1; }
        _custom_cert_blocks certificate < "$file" > "${work}/ca.pem"
    fi
    local n; n=$(grep -c '^-----BEGIN CERTIFICATE-----$' "${work}/ca.pem" 2>/dev/null || true)
    [[ "${n:-0}" -ge 1 ]] || { error "No certificate found: a PEM file, \"-----BEGIN CERTIFICATE-----\" (a .der or .cer is converted first: openssl x509 -inform der -in ca.cer -out ca.pem)"; return 1; }
    if [[ "$n" -gt 1 ]]; then
        error "${n} certificates: one CA per name. Trust the root (sudo cipi ssl trust add root.pem), and an intermediate under a name of its own only if a client needs it"
        return 1
    fi
    openssl x509 -in "${work}/ca.pem" -noout 2>/dev/null || { error "That certificate cannot be read (openssl x509)"; return 1; }
    return 0
}

# Writes <name>.crt and rebuilds the system's store. Prints nothing; 1 when
# update-ca-certificates fails (the file is then taken back out).
_ssl_trust_install() {   # <pem> <name>
    local pem="$1" name="$2" dest
    dest="${CIPI_TRUST_DIR}/${name}.crt"
    mkdir -p "$CIPI_TRUST_DIR" || return 1
    chmod 755 "$CIPI_TRUST_DIR" 2>/dev/null || true
    install -m 644 "$pem" "$dest" 2>/dev/null || cp "$pem" "$dest" || return 1
    chmod 644 "$dest" 2>/dev/null || true
    chown root:root "$dest" 2>/dev/null || true
    if ! update-ca-certificates >/dev/null 2>&1; then
        rm -f "$dest"; update-ca-certificates >/dev/null 2>&1 || true
        return 1
    fi
    return 0
}

_ssl_trust_add() {
    local file="" work rc=0
    [[ -n "${1:-}" && "${1}" != --* ]] && { file="$1"; shift; }
    unset ARG_name ARG_pem_stdin ARG_json
    parse_args "$@"
    command -v update-ca-certificates >/dev/null 2>&1 || { error "update-ca-certificates not found: apt-get install ca-certificates"; exit 1; }
    work=$(mktemp -d) || exit 1
    _ssl_trust_add_in "$work" "$file" || rc=$?
    rm -rf "$work"
    [[ $rc -eq 0 ]] || exit "$rc"
    return 0
}

_ssl_trust_add_in() {   # <work> <file>
    local work="$1" file="$2"
    _ssl_trust_read "$work" "$file" || return 1

    local facts name sha existing f
    facts=$(_ssl_trust_facts "${work}/ca.pem")
    sha=$(jq -r .sha256 <<< "$facts")
    if ! openssl x509 -in "${work}/ca.pem" -noout -checkend 0 >/dev/null 2>&1; then
        error "That certificate expired on $(jq -r .expires <<< "$facts"): nothing it signed can be trusted with it"
        return 1
    fi
    if [[ "$(jq -r .ca <<< "$facts")" != true && "$(jq -r .self_signed <<< "$facts")" != true ]]; then
        error "That is a server's certificate, not a CA's: $(jq -r .subject <<< "$facts"), issued by $(jq -r .issuer <<< "$facts")"
        echo -e "  ${DIM}Trust the CA that issued it: its root certificate, from whoever runs that CA.${NC}" >&2
        return 1
    fi

    # The same certificate already trusted, under any name: nothing to do.
    shopt -s nullglob
    for f in "${CIPI_TRUST_DIR}"/*.crt; do
        if [[ "$(openssl x509 -in "$f" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2)" == "$sha" ]]; then
            existing="${f##*/}"; existing="${existing%.crt}"
            break
        fi
    done
    shopt -u nullglob
    if [[ -n "${existing:-}" ]]; then
        if [[ "${ARG_json:-}" == "true" ]]; then
            jq -n --arg n "$existing" --argjson x "$facts" '{name: $n, added: false} + $x'
        else
            info "Already trusted, as '${existing}' — nothing changed"
        fi
        return 0
    fi

    name="${ARG_name:-}"
    if [[ -z "$name" || "$name" == "true" ]]; then
        name=$(_ssl_trust_name_from "${work}/ca.pem")
    fi
    _ssl_trust_valid_name "$name" || { error "Invalid name '${name}' — lowercase letters, digits and - (48 at most)"; return 1; }
    if [[ -f "${CIPI_TRUST_DIR}/${name}.crt" ]]; then
        error "'${name}' is another CA already: another --name=, or first: sudo cipi ssl trust remove ${name}"
        return 1
    fi

    if ! _ssl_trust_install "${work}/ca.pem" "$name"; then
        error "update-ca-certificates failed — nothing was added"
        return 1
    fi
    # What the system's store now holds is what curl, PHP and Git read.
    if ! openssl verify -CAfile "$CIPI_TRUST_BUNDLE" -partial_chain "${work}/ca.pem" >/dev/null 2>&1 \
        && ! grep -qF "$(sed -n '2p' "${work}/ca.pem")" "$CIPI_TRUST_BUNDLE" 2>/dev/null; then
        warn "The CA was added, but ${CIPI_TRUST_BUNDLE} does not show it yet: update-ca-certificates --fresh"
    fi
    log_action "SSL TRUST ADDED: ${name} ($(jq -r .subject <<< "$facts"), sha256 ${sha})"
    cipi_notify \
        "Cipi: certificate authority trusted on $(hostname)" \
        "A certificate authority was added to the server's trusted CAs.\n\nServer: $(hostname)\nName: ${name}\nSubject: $(jq -r .subject <<< "$facts")\nSHA-256: ${sha}\nExpires: $(jq -r .expires <<< "$facts")\nTime: $(notify_now)\n\nWhat it signs is now trusted by curl, PHP, Git, Composer and certbot on this server. If this was not you: sudo cipi ssl trust remove ${name}" \
        ssl_trust
    if [[ "${ARG_json:-}" == "true" ]]; then
        jq -n --arg n "$name" --argjson x "$facts" '{name: $n, added: true} + $x'
        return 0
    fi
    success "Trusted: ${name} — $(jq -r .subject <<< "$facts")"
    echo -e "  ${DIM}SHA-256 ${sha}, until $(jq -r .expires <<< "$facts")${NC}"
    echo -e "  ${DIM}curl and the health checks, PHP, Git, Composer and certbot trust what it signs from now on.${NC}"
    echo -e "  ${DIM}Node keeps its own list: NODE_EXTRA_CA_CERTS=${CIPI_TRUST_BUNDLE} for a Node process that calls it.${NC}"
}

_ssl_trust_remove() {
    local name="${1:-}"; shift || true
    unset ARG_json
    parse_args "$@"
    [[ -z "$name" || "$name" == --* ]] && { error "Usage: cipi ssl trust remove <NAME>   (see: cipi ssl trust)"; exit 1; }
    _ssl_trust_valid_name "$name" || { error "Invalid name '${name}'"; exit 1; }
    local f="${CIPI_TRUST_DIR}/${name}.crt" subject
    [[ -f "$f" ]] || { error "No trusted CA named '${name}' (see: cipi ssl trust)"; exit 1; }
    subject=$(openssl x509 -in "$f" -noout -subject -nameopt RFC2253 2>/dev/null | sed 's/^subject=//')
    rm -f "$f"
    update-ca-certificates >/dev/null 2>&1 || warn "update-ca-certificates failed: run it again (update-ca-certificates --fresh)"
    rmdir "$CIPI_TRUST_DIR" 2>/dev/null || true
    log_action "SSL TRUST REMOVED: ${name} (${subject})"
    cipi_notify \
        "Cipi: certificate authority removed on $(hostname)" \
        "A certificate authority was removed from the server's trusted CAs.\n\nServer: $(hostname)\nName: ${name}\nSubject: ${subject}\nTime: $(notify_now)" \
        ssl_trust
    if [[ "${ARG_json:-}" == "true" ]]; then
        jq -n --arg n "$name" '{name: $n, removed: true}'
        return 0
    fi
    success "No longer trusted: ${name} — ${subject}"
    local acme; acme=$(certbot_ca_server)
    [[ -n "$acme" ]] && echo -e "  ${DIM}Certificates are still asked of ${acme}: if this CA served it, sudo cipi ssl acme remove (or trust it again)${NC}"
    return 0
}

# ── acme ──────────────────────────────────────────────────────

_ssl_acme() {
    local action="${1:-show}"; shift || true
    case "$action" in
        show|status|--json) [[ "$action" == "--json" ]] && set -- --json "$@"; _ssl_acme_show "$@" ;;
        set)                _ssl_acme_set "$@" ;;
        remove|rm|reset)    _ssl_acme_remove "$@" ;;
        *) error "Usage: cipi ssl acme [show] [--json] | set --server=<directory URL> [--eab-kid=ID --eab-hmac=KEY] [--ca=<file>] | remove"; exit 1 ;;
    esac
}

# The certificates certbot renews from <server>, one name per line.
_ssl_acme_certs_from() {   # <server>
    local conf val
    shopt -s nullglob
    for conf in "${CIPI_LETSENCRYPT_DIR}/renewal"/*.conf; do
        val=$(sed -n 's/^server[[:space:]]*=[[:space:]]*//p' "$conf" 2>/dev/null | head -1 || true)
        val="${val%"${val##*[![:space:]]}"}"
        [[ "$val" == "$1" ]] && { conf="${conf##*/}"; echo "${conf%.conf}"; }
    done
    shopt -u nullglob
    return 0
}

# Asks the server for its directory: 0 when it answers as an ACME server.
# Prints curl's or the server's words when it does not.
_ssl_acme_probe() {   # <server>
    local out rc=0
    out=$(curl -sS --max-time 15 -H 'Accept: application/json' "$1" 2>&1) || rc=$?
    if [[ $rc -ne 0 ]]; then
        printf '%s\n' "$out" | tail -n 1
        return 1
    fi
    jq -e '.newAccount and .newOrder' >/dev/null 2>&1 <<< "$out" && return 0
    echo "it answers, but not with an ACME directory (no newAccount, newOrder): the URL ends in /directory"
    return 1
}

_ssl_acme_show() {
    unset ARG_json
    parse_args "$@"
    local j server kid certs="[]" reach=null why=""
    j=$(vault_read ssl-acme.json 2>/dev/null) || j='{}'
    server=$(jq -r '.server // empty' <<< "$j" 2>/dev/null || true)
    kid=$(jq -r '.eab_kid // empty' <<< "$j" 2>/dev/null || true)
    if [[ -n "$server" ]]; then
        certs=$(_ssl_acme_certs_from "$server" | jq -R . | jq -sc .)
        if why=$(_ssl_acme_probe "$server"); then reach=true; else reach=false; fi
    fi
    if [[ "${ARG_json:-}" == "true" ]]; then
        jq -n --arg s "$server" --arg k "$kid" --argjson c "$certs" --argjson r "$reach" --arg w "$why" \
            --arg at "$(jq -r '.set_at // empty' <<< "$j" 2>/dev/null)" \
            '{ca: (if $s == "" then "letsencrypt" else "custom" end), server: ($s | if . == "" then null else . end),
              eab: ($k != ""), eab_kid: ($k | if . == "" then null else . end), set_at: ($at | if . == "" then null else . end),
              reachable: $r, error: ($w | if . == "" then null else . end), certificates: $c}'
        return 0
    fi
    echo -e "\n${BOLD}Where certificates are asked for${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    if [[ -z "$server" ]]; then
        printf "  %-14s %s\n" "CA" "Let's Encrypt"
        echo -e "  ${DIM}A CA of your own (step-ca, Vault PKI, EJBCA…): sudo cipi ssl acme set --server=<its ACME directory URL>${NC}\n"
        return 0
    fi
    printf "  %-14s %s\n" "ACME server" "$server"
    printf "  %-14s %s\n" "Account key" "$([[ -n "$kid" ]] && echo "EAB, key id ${kid}" || echo "none (no external account binding)")"
    if [[ "$reach" == true ]]; then
        printf "  %-14s ${GREEN}%s${NC}\n" "Reachable" "yes"
    else
        printf "  %-14s ${RED}%s${NC} ${DIM}%s${NC}\n" "Reachable" "no" "$why"
    fi
    printf "  %-14s %s\n" "Certificates" "$(jq -r 'if length == 0 then "none yet" else join(" ") end' <<< "$certs")"
    echo ""
    echo -e "  ${DIM}New certificates of apps, previews and panels come from it; each certificate renews where it was issued.${NC}"
    echo -e "  ${DIM}Back to Let's Encrypt: sudo cipi ssl acme remove${NC}\n"
}

_ssl_acme_set() {
    unset ARG_server ARG_eab_kid ARG_eab_hmac ARG_ca ARG_json ARG_yes
    parse_args "$@"
    local server="${ARG_server:-}" kid="${ARG_eab_kid:-}" hmac="${ARG_eab_hmac:-}" why prev
    [[ -n "$server" && "$server" != "true" ]] || { error "Usage: cipi ssl acme set --server=<ACME directory URL> [--eab-kid=ID --eab-hmac=KEY] [--ca=<file>]"; exit 1; }
    if [[ ! "$server" =~ ^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~%/-]*)?$ ]]; then
        error "--server is the https:// URL of the ACME directory, e.g. https://ca.internal:9000/acme/acme/directory"
        exit 1
    fi
    [[ "$kid" == "true" ]] && kid=""; [[ "$hmac" == "true" ]] && hmac=""
    if [[ -n "$kid" && -z "$hmac" || -z "$kid" && -n "$hmac" ]]; then
        error "External account binding takes both: --eab-kid= and --eab-hmac="
        exit 1
    fi
    [[ -z "$kid" || "$kid" =~ ^[[:graph:]]{1,256}$ ]] || { error "--eab-kid: no spaces, 256 characters at most"; exit 1; }
    [[ -z "$hmac" || "$hmac" =~ ^[A-Za-z0-9_=+/-]{16,512}$ ]] || { error "--eab-hmac: the base64url key the CA gave you"; exit 1; }
    if [[ -n "${ARG_ca:-}" && "${ARG_ca}" != "true" ]]; then
        # The CA's root first, so that the server's answer below can be trusted.
        ( _ssl_trust_add "${ARG_ca}" ) || exit 1
    fi
    if ! why=$(_ssl_acme_probe "$server"); then
        error "${server} does not answer as an ACME server: ${why}"
        if grep -qiE 'certificate|SSL|TLS' <<< "$why"; then
            echo -e "  ${DIM}Its certificate is not trusted here: sudo cipi ssl trust add <root-ca.pem> (or --ca=<root-ca.pem> on this command)${NC}" >&2
        fi
        exit 1
    fi
    prev=$(certbot_ca_server)
    jq -n --arg s "$server" --arg k "$kid" --arg h "$hmac" --arg at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
        '{server: $s, set_at: $at} + (if $k != "" then {eab_kid: $k, eab_hmac: $h} else {} end)' \
        | vault_write ssl-acme.json || { error "Could not save the ACME server"; exit 1; }
    local before="Let's Encrypt"
    [[ -n "$prev" ]] && before="$prev"
    log_action "SSL ACME SET: ${server}${kid:+ (eab ${kid})} — was ${before}"
    cipi_notify \
        "Cipi: certificates now asked of ${server%%/acme*} on $(hostname)" \
        "New certificates on this server come from another ACME CA.\n\nServer: $(hostname)\nACME server: ${server}\nBefore: ${before}\nTime: $(notify_now)" \
        ssl_acme
    if [[ "${ARG_json:-}" == "true" ]]; then
        _ssl_acme_show --json
        return 0
    fi
    success "Certificates are asked of ${server} from now on"
    echo -e "  ${DIM}Apps: sudo cipi ssl install <app>   panels: sudo cipi api ssl, sudo cipi gui ssl   previews: their next deploy${NC}"
    echo -e "  ${DIM}Certificates issued before keep renewing where they came from, until they are asked for again.${NC}"
}

_ssl_acme_remove() {
    unset ARG_json
    parse_args "$@"
    local prev; prev=$(certbot_ca_server)
    if [[ -z "$prev" ]]; then
        [[ "${ARG_json:-}" == "true" ]] && { _ssl_acme_show --json; return 0; }
        info "Certificates are already asked of Let's Encrypt"
        return 0
    fi
    rm -f "${CIPI_CONFIG}/ssl-acme.json"
    log_action "SSL ACME REMOVED: ${prev} — back to Let's Encrypt"
    cipi_notify \
        "Cipi: certificates asked of Let's Encrypt again on $(hostname)" \
        "New certificates on this server come from Let's Encrypt again.\n\nServer: $(hostname)\nBefore: ${prev}\nTime: $(notify_now)" \
        ssl_acme
    if [[ "${ARG_json:-}" == "true" ]]; then
        _ssl_acme_show --json
        return 0
    fi
    success "Certificates are asked of Let's Encrypt again"
    local left; left=$(_ssl_acme_certs_from "$prev" | paste -sd' ' -)
    [[ -n "$left" ]] && echo -e "  ${DIM}Still renewing from ${prev}: ${left} — ask for them again to move them: sudo cipi ssl install <app>${NC}"
    return 0
}
