#!/bin/bash
#############################################
# Cipi — a certificate of the operator's own
#
# Beside Let's Encrypt, an app — and each of the two panels — can be served
# with a certificate that did not come from it: one bought from a CA, one
# issued by a company's own CA, one for a name that no ACME validation can
# reach (a server on a private network). Cipi takes the certificate and its
# key, checks that they are what they say, keeps them in
# /etc/ssl/cipi-custom/<owner>/ and writes the vhost with them.
#
#   cipi ssl custom <app> --cert=<file> --key=<file> [--chain=<file>]
#   cipi ssl custom <app> --pem-stdin          certificate(s) and key on stdin
#   cipi ssl custom <app> [--json]             what is installed
#   cipi ssl custom <app> --remove
#   cipi api ssl --cert=… --key=… | --pem-stdin      (cipi gui ssl the same)
#
# What is checked before anything is written: the file holds a certificate,
# the key is a private key with no passphrase (nginx cannot ask for one), the
# two belong together, the certificate is valid today, and it is valid for the
# name it will be served on. Then nginx is asked (nginx -t) with the vhost
# written: a certificate it refuses is taken out again, and what was served
# before is back.
#
# Nothing renews such a certificate: `cipi monitor` warns before it expires
# (the same check, and the same days, as for Let's Encrypt's), and `cipi ssl
# status` shows the date.
#
# The owner is the app's user, or "cipi-api" / "cipi-gui" for the panels.
# From the panel (sudo as www-data) the certificate comes on standard input
# only: a path would be a file of the server read as root for whoever asks.
#############################################

# The most a certificate file may weigh: a chain of a dozen certificates and a
# key are a few kilobytes.
[[ -z "${CUSTOM_CERT_MAX_BYTES:-}" ]] && readonly CUSTOM_CERT_MAX_BYTES=262144

custom_cert_dir() { printf '%s/%s' "$CIPI_CUSTOM_CERT_DIR" "$1"; }

custom_cert_present() {   # <owner>
    [[ -s "$(custom_cert_dir "$1")/cert.pem" && -s "$(custom_cert_dir "$1")/key.pem" ]]
}

# The blocks of one kind in a PEM text (stdin), as they are, in their order:
# what is around them — the "Bag Attributes" of an export, a text dump of the
# certificate, carriage returns — is left out.
_custom_cert_blocks() {   # <certificate|key>
    tr -d '\r' | awk -v want="$1" '
        /^-----BEGIN [A-Z0-9 ]+-----$/ {
            kind = ($0 ~ /PRIVATE KEY-----$/) ? "key" : (($0 ~ /^-----BEGIN (TRUSTED )?CERTIFICATE-----$/) ? "certificate" : "other")
            inside = 1
        }
        inside && kind == want { print }
        /^-----END [A-Z0-9 ]+-----$/ { inside = 0 }'
}

# What the command was given, written as <dir>/cert.pem and <dir>/key.pem:
# --cert, --key and --chain (files of the server), or --pem-stdin (one text
# with the certificate, the intermediates after it, and the key, in any
# order). Says why and returns 1 when there is not one certificate and one key.
custom_cert_read_input() {   # <work dir>
    local work="$1" f all
    if [[ "${ARG_pem_stdin:-}" == "true" ]]; then
        if [[ -n "${ARG_cert:-}${ARG_key:-}${ARG_chain:-}" ]]; then
            error "--pem-stdin takes the certificate and the key from standard input: not with --cert, --key or --chain"
            return 1
        fi
        all=$(head -c "$((CUSTOM_CERT_MAX_BYTES + 1))" | tr -d '\000') || all=""
        if [[ ${#all} -gt $CUSTOM_CERT_MAX_BYTES ]]; then
            error "--pem-stdin: more than $((CUSTOM_CERT_MAX_BYTES / 1024)) KB on standard input — a certificate, its chain and a key are a few"
            return 1
        fi
        [[ -n "$all" ]] || { error "--pem-stdin: nothing on standard input"; return 1; }
        printf '%s\n' "$all" | _custom_cert_blocks certificate > "${work}/cert.pem"
        printf '%s\n' "$all" | _custom_cert_blocks key > "${work}/key.pem"
    else
        if [[ "${SUDO_USER:-}" == "www-data" ]]; then
            error "From the panel a certificate comes on standard input (--pem-stdin), never as a path of the server"
            return 1
        fi
        if [[ -z "${ARG_cert:-}" || "${ARG_cert}" == "true" || -z "${ARG_key:-}" || "${ARG_key}" == "true" ]]; then
            error "A certificate and its key: --cert=<file> --key=<file> [--chain=<file>], or --pem-stdin"
            return 1
        fi
        for f in "${ARG_cert}" "${ARG_key}" ${ARG_chain:+"${ARG_chain}"}; do
            [[ "$f" != "true" && -f "$f" && -r "$f" ]] || { error "Not a readable file: ${f}"; return 1; }
            [[ "$(stat -c %s "$f" 2>/dev/null || echo 0)" -le $CUSTOM_CERT_MAX_BYTES ]] \
                || { error "${f} is more than $((CUSTOM_CERT_MAX_BYTES / 1024)) KB: not a certificate or a key"; return 1; }
        done
        {
            _custom_cert_blocks certificate < "${ARG_cert}"
            [[ -n "${ARG_chain:-}" ]] && _custom_cert_blocks certificate < "${ARG_chain}"
        } > "${work}/cert.pem"
        # The key: from --key; a file that holds both is taken for both.
        _custom_cert_blocks key < "${ARG_key}" > "${work}/key.pem"
    fi
    chmod 600 "${work}/key.pem" 2>/dev/null || true
    [[ -s "${work}/cert.pem" ]] || { error "No certificate found: a PEM file, \"-----BEGIN CERTIFICATE-----\" (a .der, .p12 or .pfx is converted with openssl first)"; return 1; }
    [[ -s "${work}/key.pem" ]]  || { error "No private key found: a PEM file, \"-----BEGIN PRIVATE KEY-----\""; return 1; }
    return 0
}

_custom_cert_count() { grep -c '^-----BEGIN \(TRUSTED \)\?CERTIFICATE-----$' "$1" 2>/dev/null || true; }

# sha256 of the public key of a certificate (the first of the file) or of a
# private key: the same for the two that belong together.
_custom_cert_pub() {   # <cert|key> <file>
    if [[ "$1" == "cert" ]]; then
        openssl x509 -in "$2" -noout -pubkey 2>/dev/null | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | awk '{print $1}'
    else
        openssl pkey -in "$2" -passin pass: -pubout -outform DER 2>/dev/null | sha256sum | awk '{print $1}'
    fi
}

# Is this certificate and this key something to serve <name…> with? The first
# name is the one it must be valid for; the others (an app's aliases) are told
# when they are not covered. Errors say what to do; CUSTOM_CERT_NOTES holds
# what is worth knowing and stops nothing.
CUSTOM_CERT_NOTES=()
custom_cert_check() {   # <cert> <key> <name> [more names…]
    local cert="$1" key="$2" primary="${3:-}" n keys names end left a b uncovered=""
    shift 3 2>/dev/null || shift $#
    CUSTOM_CERT_NOTES=()

    openssl x509 -in "$cert" -noout >/dev/null 2>&1 \
        || { error "The certificate cannot be read: not a PEM certificate, or a damaged one"; return 1; }
    keys=$(grep -c 'PRIVATE KEY-----$' "$key" 2>/dev/null || true)
    [[ "$keys" == 2 ]] || { error "One private key is expected, and the file holds $(( ${keys:-0} / 2 ))"; return 1; }
    if grep -q '^-----BEGIN ENCRYPTED PRIVATE KEY-----$\|^Proc-Type: 4,ENCRYPTED' "$key" 2>/dev/null; then
        error "The private key is protected by a passphrase: nginx starts without anyone to type it"
        echo -e "  ${DIM}Take it off, then give the new file: openssl pkey -in key.pem -out key-plain.pem${NC}"
        return 1
    fi
    openssl pkey -in "$key" -passin pass: -noout >/dev/null 2>&1 \
        || { error "The private key cannot be read: not a PEM private key, or a damaged one"; return 1; }

    a=$(_custom_cert_pub cert "$cert"); b=$(_custom_cert_pub key "$key")
    if [[ -z "$a" || "$a" != "$b" ]]; then
        error "The certificate and the private key do not belong together"
        echo -e "  ${DIM}The first certificate of the file has to be the one issued for this key — your own, before the CA's intermediates.${NC}"
        return 1
    fi

    if ! openssl x509 -in "$cert" -noout -checkend 0 >/dev/null 2>&1; then
        end=$(openssl x509 -in "$cert" -noout -enddate 2>/dev/null | cut -d= -f2-)
        error "The certificate expired on ${end:-?}"
        return 1
    fi
    end=$(openssl x509 -in "$cert" -noout -startdate 2>/dev/null | cut -d= -f2-)
    if [[ -n "$end" ]] && a=$(date -d "$end" +%s 2>/dev/null) && (( a > $(date +%s) + 300 )); then
        error "The certificate is not valid yet: it starts on ${end}"
        return 1
    fi

    names=$(cert_file_names "$cert")
    if [[ -n "$primary" ]]; then
        if [[ -z "$names" ]]; then
            error "The certificate names no host (no subjectAltName): browsers and clients do not accept one for ${primary}"
            return 1
        fi
        if ! cert_names_cover "$primary" <<< "$names"; then
            error "The certificate is not valid for ${primary}"
            echo -e "  ${DIM}It is valid for: $(paste -sd' ' - <<< "$names")${NC}"
            return 1
        fi
        for n in "$@"; do
            [[ -n "$n" && "$n" != "$primary" ]] || continue
            cert_names_cover "$n" <<< "$names" || uncovered+="${n} "
        done
        [[ -n "$uncovered" ]] && CUSTOM_CERT_NOTES+=("Not covered by this certificate: ${uncovered% } — a browser shows them as not secure")
    fi

    end=$(openssl x509 -in "$cert" -noout -enddate 2>/dev/null | cut -d= -f2-)
    if [[ -n "$end" ]] && a=$(date -d "$end" +%s 2>/dev/null); then
        left=$(( (a - $(date +%s)) / 86400 ))
        (( left <= 30 )) && CUSTOM_CERT_NOTES+=("It expires in ${left} day(s), on ${end}: nothing renews a certificate of your own")
    fi
    n=$(_custom_cert_count "$cert")
    a=$(openssl x509 -in "$cert" -noout -subject -nameopt RFC2253 2>/dev/null | sed 's/^subject=//')
    b=$(openssl x509 -in "$cert" -noout -issuer -nameopt RFC2253 2>/dev/null | sed 's/^issuer=//')
    if [[ "${n:-1}" -le 1 && -n "$a" && "$a" != "$b" ]]; then
        CUSTOM_CERT_NOTES+=("The file holds one certificate and it is not self-signed: without the CA's intermediates after it (--chain=<file>), some clients will not trust it")
    fi
    return 0
}

# The two files, in place: root's, the key readable by root alone. What was
# there before is kept beside them until custom_cert_commit or _rollback.
custom_cert_store() {   # <owner> <cert> <key>
    local d; d=$(custom_cert_dir "$1")
    mkdir -p "$d" || return 1
    chown root:root "$CIPI_CUSTOM_CERT_DIR" "$d" 2>/dev/null || true
    chmod 755 "$CIPI_CUSTOM_CERT_DIR" 2>/dev/null || true
    chmod 700 "$d" || return 1
    rm -f "${d}/cert.pem.prev" "${d}/key.pem.prev"
    [[ -f "${d}/cert.pem" ]] && mv -f "${d}/cert.pem" "${d}/cert.pem.prev"
    [[ -f "${d}/key.pem" ]]  && mv -f "${d}/key.pem"  "${d}/key.pem.prev"
    install -m 644 "$2" "${d}/cert.pem" && install -m 600 "$3" "${d}/key.pem" || return 1
    chown root:root "${d}/cert.pem" "${d}/key.pem" 2>/dev/null || true
    return 0
}

custom_cert_commit() {   # <owner>
    local d; d=$(custom_cert_dir "$1")
    rm -f "${d}/cert.pem.prev" "${d}/key.pem.prev"
}

# The certificate that was there before custom_cert_store, back; none, when
# there was none. Status 0 when one is back.
custom_cert_rollback() {   # <owner>
    local d; d=$(custom_cert_dir "$1")
    if [[ -f "${d}/cert.pem.prev" && -f "${d}/key.pem.prev" ]]; then
        mv -f "${d}/cert.pem.prev" "${d}/cert.pem"; mv -f "${d}/key.pem.prev" "${d}/key.pem"
        return 0
    fi
    custom_cert_remove "$1"
    return 1
}

custom_cert_remove() {   # <owner>
    local d; d=$(custom_cert_dir "$1")
    [[ -n "$1" && "$d" == "${CIPI_CUSTOM_CERT_DIR}/"?* && "$1" != */* && "$1" != .* ]] || return 1
    rm -rf "$d"
}

# What is installed for <owner>, as JSON: {installed: false} when nothing is.
custom_cert_info() {   # <owner>
    local d cert names end start left="" ts
    d=$(custom_cert_dir "$1"); cert="${d}/cert.pem"
    if ! custom_cert_present "$1"; then echo '{"installed":false}'; return 0; fi
    names=$(cert_file_names "$cert" | jq -Rn '[inputs | select(. != "")]' 2>/dev/null) || names="[]"
    end=$(openssl x509 -in "$cert" -noout -enddate 2>/dev/null | cut -d= -f2-)
    start=$(openssl x509 -in "$cert" -noout -startdate 2>/dev/null | cut -d= -f2-)
    if [[ -n "$end" ]] && ts=$(date -d "$end" +%s 2>/dev/null); then left=$(( (ts - $(date +%s)) / 86400 )); fi
    jq -n --argjson names "${names:-[]}" \
        --arg subject "$(openssl x509 -in "$cert" -noout -subject -nameopt RFC2253 2>/dev/null | sed 's/^subject=//')" \
        --arg issuer "$(openssl x509 -in "$cert" -noout -issuer -nameopt RFC2253 2>/dev/null | sed 's/^issuer=//')" \
        --arg start "$start" --arg end "$end" --arg left "$left" \
        --arg fp "$(openssl x509 -in "$cert" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2-)" \
        --argjson chain "$(n=$(_custom_cert_count "$cert"); echo "${n:-1}")" \
        '{installed: true, names: $names, subject: $subject, issuer: $issuer, self_signed: ($subject == $issuer),
          not_before: $start, not_after: $end, days_left: (if $left == "" then null else ($left | tonumber) end),
          chain_length: $chain, fingerprint_sha256: $fp}'
}

# The same, in lines, under a title the caller prints.
custom_cert_show() {   # <owner>
    local j; j=$(custom_cert_info "$1")
    if [[ "$(jq -r '.installed' <<< "$j")" != "true" ]]; then
        echo -e "  ${DIM}No certificate of your own is installed${NC}"
        return 0
    fi
    printf "  %-14s ${CYAN}%s${NC}\n" "Names" "$(jq -r '.names | join(" ")' <<< "$j")"
    printf "  %-14s ${CYAN}%s${NC}\n" "Issuer" "$(jq -r 'if .self_signed then "self-signed (" + .subject + ")" else .issuer end' <<< "$j")"
    printf "  %-14s ${CYAN}%s${NC}\n" "Expires" "$(jq -r '.not_after + (if .days_left == null then "" else "  (" + (.days_left | tostring) + " days)" end)' <<< "$j")"
    printf "  %-14s ${CYAN}%s${NC}\n" "Chain" "$(jq -r '.chain_length | tostring' <<< "$j") certificate(s) in the file"
    printf "  %-14s ${CYAN}%s${NC}\n" "SHA-256" "$(jq -r '.fingerprint_sha256' <<< "$j")"
}

# A work directory for the files of one command — a private key among them:
# root's alone, in memory (/run) where it can be, and removed by the caller
# when the command ends. One that a command left behind (it was killed) goes
# with the next.
[[ -z "${CUSTOM_CERT_TMP:-}" ]] && readonly CUSTOM_CERT_TMP="/run/cipi"
custom_cert_workdir() {
    local base="$CUSTOM_CERT_TMP" w
    if mkdir -p "$base" 2>/dev/null && chmod 700 "$base" 2>/dev/null; then
        find "$base" -maxdepth 1 -type d -name 'cert.*' -mmin +10 -exec rm -rf {} + 2>/dev/null || true
    else
        base="${TMPDIR:-/tmp}"
    fi
    w=$(mktemp -d "${base}/cert.XXXXXX") || return 1
    chmod 700 "$w"
    printf '%s' "$w"
}

# ── the panels ────────────────────────────────────────────────
#
# cipi api ssl and cipi gui ssl take a certificate the same way — and so do
# `cipi api <domain>`, `cipi gui <domain>` and their `move`, which end with
# the same step: with --cert=/--key= (or --pem-stdin) that step installs the
# operator's certificate, and without them it asks Let's Encrypt, as before.
# The owner is "cipi-api" or "cipi-gui".

panel_custom_cert_given() { [[ -n "${ARG_cert:-}${ARG_key:-}${ARG_chain:-}${ARG_pem_stdin:-}" ]]; }

_panel_label() { [[ "$1" == "api" ]] && echo "API" || echo "GUI"; }

# The panel's vhost is served with the certificate of the operator's own.
panel_custom_cert_active() {   # <api|gui>
    custom_cert_present "cipi-$1" \
        && grep -qF "ssl_certificate $(custom_cert_dir "cipi-$1")/cert.pem;" "/etc/nginx/sites-available/cipi-$1" 2>/dev/null
}

# The panel's vhost written again by its own writer — plain HTTP — and turned
# to HTTPS with the certificate that is on disk.
_panel_custom_cert_apply() {   # <api|gui> <domain>
    local d; d=$(custom_cert_dir "cipi-$1")
    "_${1}_create_nginx_vhost" "$2" || return 1
    nginx_ensure_ssl_snippet || return 1
    nginx_vhost_apply_tls "/etc/nginx/sites-available/cipi-$1" "${d}/cert.pem" "${d}/key.pem" "$(panel_tls_mode "$1" "$2")"
}

panel_custom_cert_install() {   # <api|gui> <domain>
    local work rc=0
    work=$(custom_cert_workdir) || { error "Could not create a work directory"; return 1; }
    _panel_custom_cert_install "$1" "$2" "$work" || rc=$?
    rm -rf "$work"
    return $rc
}

_panel_custom_cert_install() {   # <api|gui> <domain> <work dir>
    local panel="$1" domain="$2" work="$3" owner="cipi-$1" vhost="/etc/nginx/sites-available/cipi-$1" saved label note
    label=$(_panel_label "$panel")
    custom_cert_read_input "$work" || return 1
    step "Checking the certificate for ${domain}..."
    custom_cert_check "${work}/cert.pem" "${work}/key.pem" "$domain" || return 1
    saved=$(mktemp) || { error "mktemp failed"; return 1; }
    [[ -f "$vhost" ]] && cp -p "$vhost" "$saved"
    if ! custom_cert_store "$owner" "${work}/cert.pem" "${work}/key.pem"; then
        rm -f "$saved"; error "Could not write the certificate to $(custom_cert_dir "$owner")"; return 1
    fi
    # A certificate nginx refuses goes, and the panel is served as it was.
    if ! _panel_custom_cert_apply "$panel" "$domain" || ! reload_nginx; then
        [[ -s "$saved" ]] && cp -p "$saved" "$vhost"
        custom_cert_rollback "$owner" || true
        rm -f "$saved"
        reload_nginx || true
        error "nginx refused the certificate — the ${label} is served as it was"
        return 1
    fi
    rm -f "$saved"
    custom_cert_commit "$owner"
    log_action "${label} SSL INSTALLED (custom certificate): ${domain}"
    if [[ "$panel" == "api" ]]; then
        cipi_notify \
            "Cipi API SSL installed: ${domain} on $(hostname)" \
            "A certificate of the operator's own was installed for the panel API.\n\nServer: $(hostname)\nDomain: ${domain}\nTime: $(notify_now)" \
            api_ssl
    fi
    echo ""; success "Certificate of your own installed for ${domain}"
    custom_cert_show "$owner"
    for note in ${CUSTOM_CERT_NOTES[@]+"${CUSTOM_CERT_NOTES[@]}"}; do warn "$note"; done
    echo -e "  ${DIM}Nothing renews it: install the next one the same way before it expires — cipi ${panel} ssl --cert=… --key=… (cipi monitor warns ahead).${NC}"
    return 0
}

# What the certificate step of a panel does before it asks Let's Encrypt.
#   0  go on to Let's Encrypt
#   1  stop: said why
#   2  done: the panel is served with the certificate of the operator's own
# Sets PANEL_CUSTOM_SAVED to a copy of the vhost when Let's Encrypt is about to
# take the place of a custom certificate (panel_custom_cert_after puts it back
# if Let's Encrypt fails).
PANEL_CUSTOM_SAVED=""
panel_custom_cert_before() {   # <api|gui> <domain>
    local panel="$1" domain="$2" owner="cipi-$1" vhost="/etc/nginx/sites-available/cipi-$1" label
    label=$(_panel_label "$panel")
    PANEL_CUSTOM_SAVED=""
    if panel_custom_cert_given; then
        panel_custom_cert_install "$panel" "$domain" && return 2
        return 1
    fi
    custom_cert_present "$owner" || return 0
    if panel_custom_cert_active "$panel"; then
        # In use: Let's Encrypt takes its place only when told to.
        if [[ "${ARG_replace_custom:-}" != "true" ]]; then
            error "The ${label} is served with a certificate of your own: Let's Encrypt would replace it."
            echo -e "  ${DIM}To switch: cipi ${panel} ssl --replace-custom   (yours is back if Let's Encrypt fails)${NC}"
            echo -e "  ${DIM}To install a new one of your own: cipi ${panel} ssl --cert=<file> --key=<file>${NC}"
            return 1
        fi
        PANEL_CUSTOM_SAVED=$(mktemp) || { error "mktemp failed"; return 1; }
        cp -p "$vhost" "$PANEL_CUSTOM_SAVED"
        "_${panel}_create_nginx_vhost" "$domain"
        if ! reload_nginx; then
            cp -p "$PANEL_CUSTOM_SAVED" "$vhost"; rm -f "$PANEL_CUSTOM_SAVED"; PANEL_CUSTOM_SAVED=""
            reload_nginx || true
            return 1
        fi
        return 0
    fi
    # On disk and not in the vhost: the vhost was written again (a move to
    # another domain). Still valid for this name — a wildcard — it is put
    # back; otherwise it was for the old name, and goes.
    if cert_file_names "$(custom_cert_dir "$owner")/cert.pem" | cert_names_cover "$domain" \
       && openssl x509 -in "$(custom_cert_dir "$owner")/cert.pem" -noout -checkend 0 >/dev/null 2>&1; then
        local saved; saved=$(mktemp) || return 0
        [[ -f "$vhost" ]] && cp -p "$vhost" "$saved"
        if _panel_custom_cert_apply "$panel" "$domain" && reload_nginx; then
            rm -f "$saved"
            success "The certificate of your own is valid for ${domain} too: the ${label} is served with it"
            return 2
        fi
        [[ -s "$saved" ]] && cp -p "$saved" "$vhost"
        rm -f "$saved"; reload_nginx || true
    fi
    custom_cert_remove "$owner" || true
    info "The certificate of your own was not for ${domain}: removed"
    return 0
}

# After Let's Encrypt was asked: it issued (0) and the custom certificate it
# replaced goes; it failed (anything else) and the panel is back on it.
panel_custom_cert_after() {   # <api|gui> <status of the Let's Encrypt step>
    local panel="$1" rc="$2" vhost="/etc/nginx/sites-available/cipi-$1"
    [[ -n "$PANEL_CUSTOM_SAVED" ]] || return 0
    if [[ "$rc" == 0 ]]; then
        custom_cert_remove "cipi-${panel}" || true
        info "The certificate of your own of the $(_panel_label "$panel") is replaced by Let's Encrypt's, and removed from this server"
    else
        cp -p "$PANEL_CUSTOM_SAVED" "$vhost"
        reload_nginx || true
        warn "The $(_panel_label "$panel") is served with the certificate of your own again"
    fi
    rm -f "$PANEL_CUSTOM_SAVED"; PANEL_CUSTOM_SAVED=""
    return 0
}
