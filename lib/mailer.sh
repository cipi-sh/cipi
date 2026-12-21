#!/bin/bash
#############################################
# Cipi Mailer — an SMTP service to send mail through, for any number of domains
#
#   cipi mailer [status] [--json]
#   cipi mailer check [<domain>] [--json]         can this server deliver? is each domain's DNS right?
#   cipi mailer install --hostname=mail.example.com [--port=587] [--implicit=465|off]
#   cipi mailer port <n> [--implicit=<n>|off]     the port clients sign in on
#   cipi mailer access open | <ip|cidr>…          who may reach that port
#   cipi mailer domain add <domain> [--limit=<a day>] [--selector=cipi]
#   cipi mailer domain remove <domain> [--yes] | list | show <domain> | limit <domain> <n|none> | rotate <domain>
#   cipi mailer user add <user@domain> [--limit=<a day>] | password <user@domain> | remove <user@domain> | list
#   cipi mailer relay <host> [--port=587] --user=<user> [--password-stdin] | off
#   cipi mailer test <from@domain> <to>
#   cipi mailer queue [--json] | flush | delete <id>|--all
#   cipi mailer log [--lines=100] [--domain=] [--hours=24] [--json]
#   cipi mailer tls                               a certificate for its name (Let's Encrypt)
#   cipi mailer off | on | uninstall [--yes]
#
# Send-only. Postfix takes mail from whoever signs in — an app of this server
# or of another — signs it with the domain's DKIM key (OpenDKIM) and delivers
# it. No mailbox, nothing received: port 25 is not opened, and without a user
# name, a password and TLS nothing is taken. It cannot be an open relay.
#
# Two ports, and only one can be chosen:
#   in    the port clients sign in on: 587, 465, 2525, any (`port`). A provider
#         that blocks 25 or 587 for the app's server is passed with another.
#   out   to the recipients' servers it is always their port 25. Where this
#         server's own provider blocks it, another port does nothing: ask the
#         provider, or send through a relay (`relay`). `check` tries it first.
#
# A domain has its DKIM key, its users — smtp@<domain> is made with it — and a
# limit of messages a day. A user sends from addresses of its own domain and
# no other. `check` and `domain show` say the DNS records to publish (SPF,
# DKIM, DMARC) and whether each is there; for the server, its reverse DNS and
# that it comes back to the same name, its certificate, the blocklists.
#
# What Cipi cannot give is the address's reputation: a new one starts from
# nothing, and the volume has to grow by steps.
# `cipi smtp` is something else: where Cipi's own notifications are sent.
#############################################

[[ -z "${MAILER_PF:-}" ]]        && readonly MAILER_PF="/etc/postfix"
[[ -z "${MAILER_DKIM:-}" ]]      && readonly MAILER_DKIM="/etc/opendkim"
[[ -z "${MAILER_DKIM_CONF:-}" ]] && readonly MAILER_DKIM_CONF="/etc/opendkim.conf"
[[ -z "${MAILER_SASLDB:-}" ]]    && readonly MAILER_SASLDB="/etc/sasldb2"
[[ -z "${MAILER_DATA:-}" ]]      && readonly MAILER_DATA="/var/lib/cipi/mailer"
[[ -z "${MAILER_LOG:-}" ]]       && readonly MAILER_LOG="/var/log/cipi-mailer/mail.log"
[[ -z "${MAILER_PY:-}" ]]        && readonly MAILER_PY="${CIPI_LIB:-/opt/cipi/lib}/cipi-mailer.py"
# Postfix runs the limits' helper as a user of its own, who cannot read /opt/cipi/lib: a copy it can read.
[[ -z "${MAILER_POLICY_PY:-}" ]] && readonly MAILER_POLICY_PY="/usr/local/lib/cipi-mailer/cipi-mailer.py"
[[ -z "${MAILER_BIND:-}" ]]      && readonly MAILER_BIND=""
[[ -z "${MAILER_POLICY_USER:-}" ]] && readonly MAILER_POLICY_USER="cipi-mailer"
[[ -z "${MAILER_PROBE:-}" ]]     && readonly MAILER_PROBE="gmail-smtp-in.l.google.com"
[[ -z "${MAILER_F2B:-}" ]]       && readonly MAILER_F2B="/etc/fail2ban/jail.d/cipi-mailer.conf"
[[ -z "${MAILER_BLOCKLISTS:-}" ]] && readonly MAILER_BLOCKLISTS="zen.spamhaus.org bl.spamcop.net b.barracudacentral.org"
# How long the probe of port 25 may take in all, connecting included: a provider that drops the
# port (rather than refusing it) leaves a connection waiting two minutes for an answer.
[[ -z "${MAILER_PROBE_SECS:-}" ]] && readonly MAILER_PROBE_SECS=8

_ml_state() { vault_read mailer.json 2>/dev/null | jq -c 'if type == "object" then . else {} end' 2>/dev/null || echo '{}'; }
_ml_save() { vault_write mailer.json; }
_ml_get() { _ml_state | jq -r "$1"; }
mailer_installed() { [[ "$(_ml_get '.hostname // ""')" != "" ]]; }
mailer_enabled() { [[ "$(_ml_get '.enabled // false')" == true ]]; }
_ml_is_json() { [[ " $* " == *" --json "* ]]; }
_ml_need() { mailer_installed || { error "Cipi Mailer is not installed on this server: cipi mailer check, then cipi mailer install --hostname=mail.example.com"; exit 1; }; }
_ml_domain_ok() { [[ "${1:-}" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$ && ${#1} -le 253 ]]; }
_ml_user_ok() { [[ "${1:-}" =~ ^[a-z0-9][a-z0-9._-]{0,62}@.+$ ]] && _ml_domain_ok "${1#*@}"; }
_ml_port_ok() { [[ "${1:-}" =~ ^[0-9]{2,5}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 )) && [[ ! " 22 25 80 443 3306 5432 " == *" $((10#$1)) "* ]]; }
_ml_has_domain() { [[ "$(_ml_state | jq -r --arg d "$1" '.domains[$d] != null')" == true ]]; }
_ml_has_user() { [[ "$(_ml_state | jq -r --arg u "$1" '.users[$u] != null')" == true ]]; }
_ml_pc() { postconf -c "$MAILER_PF" "$@"; }
_ml_ip() { [[ -n "${MAILER_IP:-}" ]] && { echo "$MAILER_IP"; return 0; }; server_public_ip 2>/dev/null || true; }
_ml_reload() {
    [[ -n "${MAILER_NO_SERVICE:-}" ]] && return 0
    postfix -c "$MAILER_PF" check >/dev/null 2>&1 || { error "Postfix refuses its configuration: postfix check"; return 1; }
    if [[ -n "${MAILER_STANDALONE:-}" ]]; then postfix -c "$MAILER_PF" reload >/dev/null 2>&1 || postfix -c "$MAILER_PF" start >/dev/null 2>&1 || return 1
    else systemctl reload postfix >/dev/null 2>&1 || systemctl restart postfix >/dev/null 2>&1 || return 1; fi
}
_ml_dkim_reload() {
    [[ -n "${MAILER_NO_SERVICE:-}" ]] && return 0
    if [[ -n "${MAILER_STANDALONE:-}" ]]; then
        local p i; p=$(cat "${MAILER_DKIM}/opendkim.pid" 2>/dev/null || true)
        if [[ "$p" =~ ^[0-9]+$ ]] && kill "$p" 2>/dev/null; then for i in $(seq 1 40); do kill -0 "$p" 2>/dev/null || break; sleep 0.25; done; fi
        opendkim -x "$MAILER_DKIM_CONF" >/dev/null 2>&1 || return 1; sleep 0.5
    else systemctl restart opendkim >/dev/null 2>&1 || return 1; fi
}

# ── what Postfix and OpenDKIM read, written whole from Cipi's record ──
_ml_write_maps() {
    local s; s=$(_ml_state)
    # A user sends from the addresses of its own domain: every user of a domain, for that domain.
    jq -r '.users // {} | keys | group_by(split("@")[1]) | .[] | "@" + (.[0] | split("@")[1]) + " " + join(",")' <<< "$s" > "${MAILER_PF}/cipi-sender-login"
    jq -c '{users: (.users // {} | map_values(.limit // 0)), domains: (.domains // {} | map_values(.limit // 0))}' <<< "$s" > "${MAILER_DATA}/limits.json"
    chmod 644 "${MAILER_PF}/cipi-sender-login" "${MAILER_DATA}/limits.json"
    jq -r --arg k "${MAILER_DKIM}/keys" '.domains // {} | to_entries[] | "\(.value.selector)._domainkey.\(.key) \(.key):\(.value.selector):\($k)/\(.key)/\(.value.selector).private"' <<< "$s" > "${MAILER_DKIM}/key.table"
    jq -r '.domains // {} | to_entries[] | "*@\(.key) \(.value.selector)._domainkey.\(.key)"' <<< "$s" > "${MAILER_DKIM}/signing.table"
}

_ml_cert() {   # the certificate of its name: Let's Encrypt's when there is one, else one signed by itself
    local h; h=$(_ml_get '.hostname')
    if [[ -s "/etc/letsencrypt/live/${h}/fullchain.pem" && -z "${MAILER_NO_LE:-}" ]]; then echo "/etc/letsencrypt/live/${h}/fullchain.pem /etc/letsencrypt/live/${h}/privkey.pem letsencrypt"; return 0; fi
    if [[ ! -s "${MAILER_PF}/cipi-selfsigned.pem" ]]; then
        openssl req -x509 -newkey rsa:2048 -nodes -keyout "${MAILER_PF}/cipi-selfsigned.key" -out "${MAILER_PF}/cipi-selfsigned.pem" -days 825 -subj "/CN=${h}" -addext "subjectAltName=DNS:${h}" >/dev/null 2>&1 || return 1
        chmod 600 "${MAILER_PF}/cipi-selfsigned.key"
    fi
    echo "${MAILER_PF}/cipi-selfsigned.pem ${MAILER_PF}/cipi-selfsigned.key self-signed"
}

_ml_submission() {   # <address:port> <tls: encrypt|wrapper>
    local wrap=""; [[ "$2" == wrapper ]] && wrap=$'\n  -o smtpd_tls_wrappermode=yes'
    cat <<EOF
${1} inet n - n - - smtpd
  -o syslog_name=postfix/cipi-submission${wrap}
  -o smtpd_tls_security_level=encrypt
  -o smtpd_tls_auth_only=yes
  -o smtpd_sasl_auth_enable=yes
  -o smtpd_sasl_type=cyrus
  -o smtpd_sasl_path=smtpd
  -o smtpd_sasl_security_options=noanonymous
  -o smtpd_sasl_local_domain=
  -o smtpd_client_restrictions=permit_sasl_authenticated,reject
  -o smtpd_helo_restrictions=
  -o smtpd_sender_login_maps=texthash:${MAILER_PF}/cipi-sender-login
  -o smtpd_sender_restrictions=reject_sender_login_mismatch
  -o smtpd_relay_restrictions=permit_sasl_authenticated,reject
  -o { smtpd_recipient_restrictions = check_policy_service unix:private/cipi-policy, permit_sasl_authenticated, reject }
  -o smtpd_milters=${MAILER_MILTER:-unix:opendkim/opendkim.sock}
EOF
}

_ml_write_postfix() {
    local s h port imp cert key kind bind="${MAILER_BIND}" relay
    s=$(_ml_state); h=$(jq -r '.hostname' <<< "$s"); port=$(jq -r '.port // 587' <<< "$s"); imp=$(jq -r '.implicit // ""' <<< "$s")
    read -r cert key kind <<< "$(_ml_cert)" || return 1
    relay=$(jq -r 'if .relay then "[" + .relay.host + "]:" + (.relay.port | tostring) else "" end' <<< "$s")
    {
        echo "# Managed by Cipi (cipi mailer) — written whole by its commands, do not edit."
        printf '%s\n' "compatibility_level = 3.6" "myhostname = ${h}" "myorigin = ${h}" "mydestination =" "mynetworks = 127.0.0.0/8" "inet_interfaces = ${MAILER_INTERFACES:-all}" "inet_protocols = ipv4" \
            "alias_maps =" "alias_database =" "local_transport = error:5.1.1 this server keeps no mailbox" "smtpd_banner = \$myhostname ESMTP" "biff = no" "append_dot_mydomain = no" "disable_vrfy_command = yes" \
            "authorized_submit_users = root" "message_size_limit = 26214400" "maximal_queue_lifetime = 2d" "bounce_queue_lifetime = 1d" \
            "smtpd_tls_cert_file = ${cert}" "smtpd_tls_key_file = ${key}" "smtpd_tls_protocols = >=TLSv1.2" "smtpd_tls_loglevel = 1" "smtp_tls_security_level = may" "smtp_tls_loglevel = 1" \
            "smtp_tls_CApath = /etc/ssl/certs" "milter_default_action = tempfail" "milter_protocol = 6" "non_smtpd_milters = ${MAILER_MILTER:-unix:opendkim/opendkim.sock}" \
            "smtpd_sasl_authenticated_header = no" "cyrus_sasl_config_path = ${MAILER_PF}/sasl" "maillog_file = ${MAILER_LOG}"
        [[ -n "${MAILER_PF_EXTRA:-}" ]] && printf '%b\n' "$MAILER_PF_EXTRA"
        if [[ -n "$relay" ]]; then
            printf '%s\n' "relayhost = ${relay}" "smtp_sasl_auth_enable = yes" "smtp_sasl_password_maps = texthash:${MAILER_PF}/cipi-relay-pass" "smtp_sasl_security_options = noanonymous" "smtp_tls_security_level = encrypt"
        fi
    } > "${MAILER_PF}/main.cf"
    {
        echo "# Managed by Cipi (cipi mailer) — written whole by its commands, do not edit."
        echo "# No smtpd on port 25: this server receives nothing. Mail is taken on the ports below, from users who sign in."
        if [[ "$(jq -r '.enabled // false' <<< "$s")" == true ]]; then
            _ml_submission "${bind:+${bind}:}${port}" encrypt
            [[ -n "$imp" ]] && _ml_submission "${bind:+${bind}:}${imp}" wrapper
        fi
        printf '%s\n' "cipi-policy unix - n n - 0 spawn user=${MAILER_POLICY_USER} argv=/usr/bin/python3 -I ${MAILER_POLICY_PY} policy ${MAILER_DATA}/limits.json ${MAILER_DATA}/limits.sqlite"
        printf '%s\n' "pickup    unix  n       -       n       60      1       pickup" "cleanup   unix  n       -       n       -       0       cleanup" "qmgr      unix  n       -       n       300     1       qmgr" \
            "tlsmgr    unix  -       -       n       1000?   1       tlsmgr" "rewrite   unix  -       -       n       -       -       trivial-rewrite" "bounce    unix  -       -       n       -       0       bounce" \
            "defer     unix  -       -       n       -       0       bounce" "trace     unix  -       -       n       -       0       bounce" "verify    unix  -       -       n       -       1       verify" \
            "flush     unix  n       -       n       1000?   0       flush" "proxymap  unix  -       -       n       -       -       proxymap" "proxywrite unix -       -       n       -       1       proxymap" \
            "smtp      unix  -       -       n       -       -       smtp" "relay     unix  -       -       n       -       -       smtp" "showq     unix  n       -       n       -       -       showq" \
            "error     unix  -       -       n       -       -       error" "retry     unix  -       -       n       -       -       error" "discard   unix  -       -       n       -       -       discard" \
            "local     unix  -       n       n       -       -       local" "virtual   unix  -       n       n       -       -       virtual" "lmtp      unix  -       -       n       -       -       lmtp" \
            "anvil     unix  -       -       n       -       1       anvil" "scache    unix  -       -       n       -       1       scache" "postlog   unix-dgram n  -       n       -       1       postlogd"
    } > "${MAILER_PF}/master.cf"
    install -d -m 755 "${MAILER_PF}/sasl" "$(dirname "$MAILER_POLICY_PY")"
    cmp -s "$MAILER_PY" "$MAILER_POLICY_PY" 2>/dev/null || install -m 644 "$MAILER_PY" "$MAILER_POLICY_PY"
    printf '%s\n' "pwcheck_method: auxprop" "auxprop_plugin: sasldb" "mech_list: PLAIN LOGIN" "sasldb_path: ${MAILER_SASLDB}" > "${MAILER_PF}/sasl/smtpd.conf"
    [[ -f "${MAILER_PF}/cipi-relay-pass" ]] || { : > "${MAILER_PF}/cipi-relay-pass"; chmod 600 "${MAILER_PF}/cipi-relay-pass"; }
    printf '%s\n' "# Managed by Cipi (cipi mailer)." "Syslog yes" "LogWhy yes" "UMask 007" "Mode s" "Canonicalization relaxed/relaxed" "OversignHeaders From" "SignatureAlgorithm rsa-sha256" \
        "Socket ${MAILER_DKIM_SOCKET:-local:/var/spool/postfix/opendkim/opendkim.sock}" "PidFile ${MAILER_DKIM}/opendkim.pid" "UserID opendkim" "KeyTable refile:${MAILER_DKIM}/key.table" "SigningTable refile:${MAILER_DKIM}/signing.table" \
        ${MAILER_DKIM_EXTRA:+"$MAILER_DKIM_EXTRA"} > "$MAILER_DKIM_CONF"
    _ml_write_maps
}

_ml_firewall() {   # the ports of the record, open to everyone or to the addresses of the record
    command -v ufw >/dev/null 2>&1 && [[ -z "${MAILER_NO_FIREWALL:-}" ]] || return 0
    local s p a n; s=$(_ml_state)
    while read -r n; do [[ "$n" =~ ^[0-9]+$ ]] && yes | ufw delete "$n" >/dev/null 2>&1 || true; done < <(ufw status numbered 2>/dev/null | sed -n 's/^\[ *\([0-9]*\)\].*cipi-mailer.*/\1/p' | sort -rn)
    [[ "$(jq -r '.enabled // false' <<< "$s")" == true ]] || return 0
    for p in $(jq -r '[.port, .implicit] | map(select(. != null and . != "")) | .[]' <<< "$s"); do
        if [[ "$(jq -r '.access // [] | length' <<< "$s")" == 0 ]]; then ufw allow "${p}/tcp" comment 'cipi-mailer' >/dev/null 2>&1 || true
        else for a in $(jq -r '.access[]' <<< "$s"); do ufw allow from "$a" to any port "$p" proto tcp comment 'cipi-mailer' >/dev/null 2>&1 || true; done; fi
    done
    if [[ -d "$(dirname "$MAILER_F2B")" ]]; then
        printf '%s\n' "# Managed by Cipi (cipi mailer): failed sign-ins to the mail service." "[postfix-sasl]" "enabled = true" "filter = postfix[mode=auth]" "port = $(jq -r '[.port, .implicit] | map(select(. != null and . != "") | tostring) | join(",")' <<< "$s")" "logpath = ${MAILER_LOG}" "backend = auto" "maxretry = 5" > "$MAILER_F2B"
        systemctl reload fail2ban >/dev/null 2>&1 || true
    fi
}

_ml_apply() { _ml_write_postfix && _ml_firewall && _ml_dkim_reload && _ml_reload; }

# ── DNS, as the world sees it ──
_ml_dig() { dig +short +time=3 +tries=1 "$@" 2>/dev/null | tr -d '\r' || true; }
_ml_txt() { _ml_dig TXT "$1" | sed -e 's/" "//g' -e 's/^"//' -e 's/"$//'; }
_ml_dkim_public() { sed -n 's/.*p=\([A-Za-z0-9+\/=]*\).*/\1/p' <(tr -d '"\n\t ' < "${MAILER_DKIM}/keys/${1}/${2}.txt" 2>/dev/null) | head -n 1; }

_ml_row() { jq -n --arg id "$1" --arg st "$2" --arg t "$3" --arg d "${4:-}" --arg fix "${5:-}" '{id: $id, status: $st, title: $t, detail: (if $d == "" then null else $d end), fix: (if $fix == "" then null else $fix end)}'; }

# The greeting of the mail server on port 25 that the probe reaches, or nothing — in
# MAILER_PROBE_SECS at most, connecting included.
_ml_probe25() {
    timeout "$MAILER_PROBE_SECS" bash -c 'exec 3<>"/dev/tcp/$1/$2" && IFS= read -r -t "$3" r <&3 && printf "%s\n" "$r"' _ \
        "$MAILER_PROBE" "${MAILER_PROBE_PORT:-25}" "$MAILER_PROBE_SECS" 2>/dev/null | head -c 120 || true
}

mailer_check_server_json() {
    local rows="[]" ip h ptr fwd probe st cert key kind end r listed="" unknown="" zone rev="" a ask relay
    ip=$(_ml_ip); h=$(_ml_get '.hostname // ""'); [[ -n "$h" ]] || h="${MAILER_HOSTNAME_HINT:-}"
    relay=$(_ml_get '.relay.host // ""')
    add() { rows=$(jq -c --argjson r "$1" '. + [$r]' <<< "$rows"); }
    # Every question that goes out is asked at once, each into a file of its own: the
    # check takes as long as the slowest of them, not as long as all of them together.
    ask=$(mktemp -d)
    [[ -n "$relay" ]] || _ml_probe25 > "${ask}/probe" &
    if [[ -n "$h" ]]; then
        _ml_dig A "$h" > "${ask}/a" &
        _ml_dig -x "${ip:-0.0.0.0}" > "${ask}/ptr" &
    fi
    if [[ "$ip" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
        rev="${BASH_REMATCH[4]}.${BASH_REMATCH[3]}.${BASH_REMATCH[2]}.${BASH_REMATCH[1]}"
        for zone in $MAILER_BLOCKLISTS; do _ml_dig A "${rev}.${zone}" > "${ask}/bl.${zone}" & done
    fi
    wait
    # 1. out: the recipients' port 25
    if [[ -n "$relay" ]]; then add "$(_ml_row port25 skip "Port 25 out" "mail leaves through the relay ${relay}: this server's own port 25 is not used")"
    else
        probe=$(cat "${ask}/probe" 2>/dev/null || true)
        if [[ "$probe" == 220* ]]; then add "$(_ml_row port25 ok "Port 25 out" "this server reaches other mail servers")"
        else add "$(_ml_row port25 fail "Port 25 out" "no answer from ${MAILER_PROBE}:${MAILER_PROBE_PORT:-25} in ${MAILER_PROBE_SECS} s — the provider of this server is most likely blocking it" "Ask the provider to open outbound port 25 for ${ip:-this server}, or send through a relay: cipi mailer relay <host> --user=<user>. The port clients sign in on does not change this.")"; fi
    fi
    # 2. the name it presents, and the way back from its address
    if [[ -z "$h" ]]; then add "$(_ml_row hostname skip "Its name" "not installed yet: cipi mailer install --hostname=mail.example.com")"
    else
        fwd=$(grep -E '^[0-9.]+$' "${ask}/a" 2>/dev/null | head -n 1 || true)
        if [[ -n "$ip" && "$fwd" == "$ip" ]]; then add "$(_ml_row hostname ok "Its name" "${h} is ${ip}")"
        else add "$(_ml_row hostname fail "Its name" "${h} is ${fwd:-nowhere}, this server is ${ip:-unknown}" "DNS: ${h}.  A  ${ip:-<the address of this server>}")"; fi
        ptr=$(head -n 1 "${ask}/ptr" 2>/dev/null | sed 's/\.$//' || true)
        if [[ -n "$ptr" && "${ptr,,}" == "${h,,}" ]]; then add "$(_ml_row ptr ok "Reverse DNS" "${ip} is ${ptr}, and ${ptr} is ${ip}")"
        elif [[ -n "$ptr" ]]; then add "$(_ml_row ptr warn "Reverse DNS" "${ip} is ${ptr}, not ${h}: some recipients want the two to be the same" "In the provider's panel set the reverse DNS (PTR) of ${ip} to ${h}")"
        else add "$(_ml_row ptr fail "Reverse DNS" "${ip:-this server} has no reverse DNS: Gmail, Outlook and many others refuse mail from it" "In the provider's panel set the reverse DNS (PTR) of ${ip:-the address} to ${h}")"; fi
        if mailer_installed; then
            read -r cert key kind <<< "$(_ml_cert)"
            end=$(openssl x509 -noout -enddate -in "$cert" 2>/dev/null | cut -d= -f2)
            if [[ "$kind" == letsencrypt ]]; then add "$(_ml_row tls ok "Certificate" "Let's Encrypt, until ${end}")"
            else add "$(_ml_row tls warn "Certificate" "signed by itself: a client that checks certificates refuses it" "cipi mailer tls  (${h} has to point here first)")"; fi
        fi
    fi
    # 3. blocklists
    if [[ -n "$rev" ]]; then
        for zone in $MAILER_BLOCKLISTS; do
            a=$(grep -E '^127\.' "${ask}/bl.${zone}" 2>/dev/null | head -n 1 || true)
            # 127.255.255.x: the list refuses the resolver that asked — not an answer about the address.
            if [[ "$a" == 127.255.255.* ]]; then unknown+="${zone} "; elif [[ -n "$a" ]]; then listed+="${zone} "; fi
        done
        if [[ -n "$listed" ]]; then add "$(_ml_row blocklist fail "Blocklists" "${ip} is listed on ${listed% }" "Ask each list to remove it (their own site says how); mail from a listed address is refused or goes to spam")"
        else add "$(_ml_row blocklist ok "Blocklists" "${ip} is on none of the lists asked${unknown:+ (${unknown% } would not answer this resolver)}")"; fi
    fi
    rm -rf "${ask:?}"
    printf '%s\n' "$rows"
}

mailer_domain_records_json() {   # <domain> — what to publish, and whether each is there
    local d="$1" s sel pub ip h rows="[]" have spf dmarc mx relay want
    s=$(_ml_state); sel=$(jq -r --arg d "$d" '.domains[$d].selector' <<< "$s"); pub=$(_ml_dkim_public "$d" "$sel"); ip=$(_ml_ip); h=$(jq -r '.hostname' <<< "$s"); relay=$(jq -r '.relay.host // ""' <<< "$s")
    add() { rows=$(jq -c --argjson r "$1" '. + [$r]' <<< "$rows"); }
    rec() { jq -n --arg id "$1" --arg st "$2" --arg t "$3" --arg name "$4" --arg type "$5" --arg value "$6" --arg d "${7:-}" '{id: $id, status: $st, title: $t, record: {name: $name, type: $type, value: $value}, detail: (if $d == "" then null else $d end)}'; }
    # The four questions at once, as for the server.
    local ask; ask=$(mktemp -d)
    _ml_txt "$d" > "${ask}/spf" &
    _ml_txt "${sel}._domainkey.${d}" > "${ask}/dkim" &
    _ml_txt "_dmarc.${d}" > "${ask}/dmarc" &
    _ml_dig MX "$d" > "${ask}/mx" &
    wait
    spf=$(grep -i '^v=spf1' "${ask}/spf" | head -n 1 || true)
    want="v=spf1 ip4:${ip:-<this server>} ~all"
    if [[ -z "$spf" ]]; then add "$(rec spf fail "SPF" "$d" TXT "$want" "no SPF record: recipients cannot tell this server may send for ${d}")"
    elif [[ -n "$relay" ]]; then add "$(rec spf warn "SPF" "$d" TXT "$spf" "mail leaves through ${relay}: the record has to include what that relay says (its include:)")"
    elif [[ -n "$ip" && ( "$spf" == *"ip4:${ip}"* || "$spf" == *"a:${h}"* ) ]]; then add "$(rec spf ok "SPF" "$d" TXT "$spf")"
    else add "$(rec spf warn "SPF" "$d" TXT "${spf/ ~all/ ip4:${ip} ~all}" "there is a record, and this server (${ip}) is not named in it: add ip4:${ip} to it — one SPF record, not two")"; fi
    have=$(tr -d ' ' < "${ask}/dkim" | sed -n 's/.*p=\([A-Za-z0-9+\/=]*\).*/\1/p' | head -n 1 || true)
    if [[ -n "$pub" && "$have" == "$pub" ]]; then add "$(rec dkim ok "DKIM" "${sel}._domainkey.${d}" TXT "v=DKIM1; k=rsa; p=${pub}")"
    elif [[ -n "$have" ]]; then add "$(rec dkim fail "DKIM" "${sel}._domainkey.${d}" TXT "v=DKIM1; k=rsa; p=${pub}" "the record holds another key: signatures would not verify")"
    else add "$(rec dkim fail "DKIM" "${sel}._domainkey.${d}" TXT "v=DKIM1; k=rsa; p=${pub}" "no record: signatures cannot be verified")"; fi
    dmarc=$(grep -i '^v=DMARC1' "${ask}/dmarc" | head -n 1 || true)
    if [[ -n "$dmarc" ]]; then add "$(rec dmarc ok "DMARC" "_dmarc.${d}" TXT "$dmarc")"
    else add "$(rec dmarc warn "DMARC" "_dmarc.${d}" TXT "v=DMARC1; p=none; rua=mailto:postmaster@${d}" "no policy: Gmail and Yahoo ask one of whoever sends in volume. p=none only reports; tighten it once the reports are clean")"; fi
    mx=$(head -n 1 "${ask}/mx" || true)
    rm -rf "${ask:?}"
    [[ -n "$mx" ]] && add "$(jq -n --arg m "$mx" '{id: "mx", status: "ok", title: "MX", record: null, detail: ("replies and bounces go to " + $m)}')" \
        || add "$(jq -n --arg d "$d" '{id: "mx", status: "warn", title: "MX", record: null, detail: ($d + " receives no mail: replies and bounces are lost, and some recipients distrust a sender that cannot be answered")}')"
    printf '%s\n' "$rows"
}

_ml_mark() { case "$1" in ok) echo "${GREEN}✓${NC}" ;; warn) echo "${YELLOW}!${NC}" ;; fail) echo "${RED}✗${NC}" ;; *) echo "${DIM}-${NC}" ;; esac; }

_ml_check() {
    local d="${1:-}"; [[ "$d" == --* ]] && d=""
    local j server domains='{}' x
    # The public address once, in this shell: every check below runs in a subshell of
    # its own and would otherwise ask the internet for it again.
    [[ -n "${MAILER_IP:-}" ]] || server_public_ip > /dev/null 2>&1 || true
    server=$(mailer_check_server_json)
    if mailer_installed; then
        for x in $(_ml_state | jq -r '.domains // {} | keys[]'); do [[ -z "$d" || "$d" == "$x" ]] && domains=$(jq -c --arg d "$x" --argjson r "$(mailer_domain_records_json "$x")" '.[$d] = $r' <<< "$domains"); done
        [[ -z "$d" ]] || _ml_has_domain "$d" || { error "No domain '${d}' — cipi mailer domain list"; exit 1; }
    fi
    j=$(jq -n --argjson s "$server" --argjson d "$domains" --arg ip "$(_ml_ip)" --arg h "$(_ml_get '.hostname // ""')" \
        '{ip: (if $ip == "" then null else $ip end), hostname: (if $h == "" then null else $h end), server: $s, domains: $d, ready: (all($s[]; .status != "fail") and all($d[][]; .status != "fail"))}')
    if _ml_is_json "$@"; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}Can this server send mail?${NC}"
    jq -r '.server[] | [.status, .title, (.detail // ""), (.fix // "")] | @tsv' <<< "$j" | while IFS=$'\t' read -r st t de fix; do
        printf "  %b %-13s %s\n" "$(_ml_mark "$st")" "$t" "$de"
        [[ -n "$fix" ]] && echo -e "      ${DIM}${fix}${NC}"
    done
    for x in $(jq -r '.domains | keys[]' <<< "$j"); do
        echo -e "\n${BOLD}${x}${NC}"
        jq -r --arg d "$x" '.domains[$d][] | [.status, .title, (.detail // ""), (.record.name // ""), (.record.type // ""), (.record.value // "")] | @tsv' <<< "$j" | while IFS=$'\t' read -r st t de n ty v; do
            printf "  %b %-6s %s\n" "$(_ml_mark "$st")" "$t" "$de"
            [[ -n "$n" && "$st" != ok ]] && echo -e "      ${DIM}${n}.  ${ty}  ${v}${NC}"
        done
    done
    echo ""; return 0
}

# ── install, ports, access ──
_ml_install() {
    unset ARG_hostname ARG_port ARG_implicit 2>/dev/null || true; parse_args "$@"
    local h="${ARG_hostname:-}" port="${ARG_port:-587}" imp="${ARG_implicit:-}"
    h="${h,,}"; _ml_domain_ok "$h" || { error "Which name does it present? --hostname=mail.example.com — a name that points to this server, and that its reverse DNS will say"; exit 1; }
    _ml_port_ok "$port" || { error "--port is the port clients sign in on: 587, 465, 2525 — not 22, 25, 80, 443 or a database's"; exit 1; }
    [[ "$imp" == off || "$imp" == true ]] && imp=""
    [[ -z "$imp" ]] || { _ml_port_ok "$imp" && [[ "$imp" != "$port" ]]; } || { error "--implicit is another port, with TLS from the first byte: 465"; exit 1; }
    mailer_installed && { error "Cipi Mailer is installed already (${h}): cipi mailer port, cipi mailer domain add"; exit 1; }
    if [[ -z "${MAILER_NO_PACKAGES:-}" ]]; then
        if [[ -s "${MAILER_PF}/main.cf" ]] && ! grep -q 'Managed by Cipi' "${MAILER_PF}/main.cf"; then error "Postfix is configured on this server by something else (${MAILER_PF}/main.cf): Cipi does not write over it"; exit 1; fi
        step "Installing Postfix, OpenDKIM and SASL..."
        echo "postfix postfix/main_mailer_type select No configuration" | debconf-set-selections 2>/dev/null || true
        DEBIAN_FRONTEND=noninteractive apt-get install -y -q postfix sasl2-bin libsasl2-modules opendkim opendkim-tools dnsutils >/dev/null 2>&1 || { error "The packages could not be installed (apt-get install postfix opendkim sasl2-bin)"; exit 1; }
        id "$MAILER_POLICY_USER" >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin "$MAILER_POLICY_USER" 2>/dev/null || true
        install -d -m 750 -o opendkim -g postfix /var/spool/postfix/opendkim 2>/dev/null || true
        usermod -aG opendkim postfix 2>/dev/null || true
    fi
    install -d -m 755 "$MAILER_PF" "$MAILER_DKIM" "${MAILER_DKIM}/keys" "$(dirname "$MAILER_LOG")"
    install -d -m 750 -o "$MAILER_POLICY_USER" "$MAILER_DATA" 2>/dev/null || install -d -m 755 "$MAILER_DATA"
    chown -R opendkim "$MAILER_DKIM" 2>/dev/null || true
    jq -n -c --arg h "$h" --argjson p "$((10#$port))" --arg i "$imp" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{enabled: true, hostname: $h, port: $p, implicit: (if $i == "" then null else ($i | tonumber) end), access: [], domains: {}, users: {}, since: $t}' | _ml_save
    _ml_apply || { error "The mail service did not start: postfix check, journalctl -u postfix"; exit 1; }
    log_action "MAILER: installed (${h}, port ${port}${imp:+, implicit TLS ${imp}})"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi Mailer installed on $(hostname)" "An SMTP service to send mail through was installed.\n\nName: ${h}\nPort: ${port}${imp:+ (and ${imp}, implicit TLS)}\nServer: $(hostname)" mailer_config || true
    success "Cipi Mailer is ready: ${h}, port ${port}${imp:+ and ${imp} (TLS from the first byte)} — a user name, a password and TLS, always"
    echo -e "  ${DIM}Next: cipi mailer domain add example.com — then the DNS records it shows, and cipi mailer check.${NC}"
}

_ml_port() {
    _ml_need; local port="${1:-}"; shift || true
    unset ARG_implicit 2>/dev/null || true; parse_args "$@"
    _ml_port_ok "$port" || { error "A port clients can reach: 587, 465, 2525 — not 22, 25, 80, 443 or a database's"; exit 1; }
    local s imp; s=$(_ml_state); imp=$(jq -r '.implicit // ""' <<< "$s")
    if [[ -n "${ARG_implicit:-}" ]]; then imp="$ARG_implicit"; [[ "$imp" == off ]] && imp=""; fi
    [[ -z "$imp" ]] || { _ml_port_ok "$imp" && [[ "$imp" != "$port" ]]; } || { error "--implicit is another port (465), or off"; exit 1; }
    jq -c --argjson p "$((10#$port))" --arg i "$imp" '.port = $p | .implicit = (if $i == "" then null else ($i | tonumber) end)' <<< "$s" | _ml_save
    _ml_apply || { printf '%s\n' "$s" | _ml_save; _ml_apply || true; error "Postfix refused the new port — back as it was"; exit 1; }
    log_action "MAILER: port ${port}${imp:+, implicit TLS ${imp}}"
    success "Clients sign in on port ${port}${imp:+ (and ${imp}, TLS from the first byte)} — the old one is closed"
    echo -e "  ${DIM}This is the way in. To the recipients' servers mail still leaves on their port 25: cipi mailer check.${NC}"
}

_ml_access() {
    _ml_need
    local list="[]" a
    if [[ "${1:-}" != open ]]; then
        (( $# >= 1 )) || { error "cipi mailer access open — or the addresses that may reach it: cipi mailer access 203.0.113.7 10.0.0.0/8"; exit 1; }
        for a in "$@"; do [[ "$a" =~ ^[0-9A-Fa-f:.]{2,45}(/[0-9]{1,3})?$ ]] || { error "'${a}' is not an address or a network"; exit 1; }; list=$(jq -c --arg a "$a" '. + [$a] | unique' <<< "$list"); done
    fi
    _ml_state | jq -c --argjson l "$list" '.access = $l' | _ml_save; _ml_firewall
    log_action "MAILER: access $(jq -r 'if length == 0 then "open" else join(" ") end' <<< "$list")"
    success "The mail port is $(jq -r 'if length == 0 then "open to everyone — a user name and a password are still asked" else "reached only from " + join(", ") end' <<< "$list")"
}

# ── domains and users ──
_ml_set_password() {   # <user@domain> → a new password on stdout
    local u="$1" pw; pw=$(generate_password 32)
    printf '%s\n' "$pw" | saslpasswd2 -f "$MAILER_SASLDB" -c -p -u "${u#*@}" "${u%@*}" >/dev/null 2>&1 || return 1
    chown root:postfix "$MAILER_SASLDB" 2>/dev/null || true; chmod 640 "$MAILER_SASLDB"
    printf '%s' "$pw"
}

_ml_creds_show() {   # <user> <password>
    local s; s=$(_ml_state)
    echo -e "  Host: ${CYAN}$(jq -r '.hostname' <<< "$s")${NC}  Port: ${CYAN}$(jq -r '.port' <<< "$s")${NC} (STARTTLS)$(jq -r 'if .implicit then "  or " + (.implicit | tostring) + " (TLS)" else "" end' <<< "$s")  User: ${CYAN}${1}${NC}  Password: ${CYAN}${2}${NC}"
    echo -e "  ${YELLOW}Save this password: it is not shown again.${NC}"
    echo -e "  ${DIM}Laravel: MAIL_MAILER=smtp MAIL_HOST=$(jq -r '.hostname' <<< "$s") MAIL_PORT=$(jq -r '.port' <<< "$s") MAIL_USERNAME=${1} MAIL_PASSWORD=… MAIL_ENCRYPTION=tls MAIL_FROM_ADDRESS=<anything>@${1#*@}${NC}"
}

_ml_domain() {
    _ml_need; local act="${1:-list}"; [[ "$act" == --* ]] && act=list || { shift || true; }
    local d="${1:-}"; d="${d,,}"; local s; s=$(_ml_state)
    case "$act" in
        list|ls)
            local usage; usage=$(python3 -I "$MAILER_PY" usage "${MAILER_DATA}/limits.json" "${MAILER_DATA}/limits.sqlite" 2>/dev/null || echo '{"domains":{}}')
            local j; j=$(jq -c --argjson u "$usage" '[.domains // {} | to_entries[] | .key as $d | {domain: $d, selector: .value.selector, limit: (.value.limit // 0), sent_today: ($u.domains[$d] // 0), created_at: .value.created_at}]' <<< "$s")
            j=$(jq -c --argjson s "$s" 'map(. as $r | . + {users: [$s.users // {} | keys[] | select(endswith("@" + $r.domain))]})' <<< "$j")
            if _ml_is_json "$@"; then jq -n --argjson d "$j" '{domains: $d}'; return 0; fi
            [[ "$(jq 'length' <<< "$j")" != 0 ]] || { echo -e "\n  No domain yet: cipi mailer domain add example.com\n"; return 0; }
            echo ""; printf "  %-30s %-9s %-12s %s\n" "DOMAIN" "TODAY" "A DAY" "USERS"
            jq -r '.[] | [.domain, (.sent_today | tostring), (if .limit == 0 then "no limit" else (.limit | tostring) end), (.users | join(" "))] | @tsv' <<< "$j" | while IFS=$'\t' read -r a b c e; do printf "  %-30s %-9s %-12s %s\n" "$a" "$b" "$c" "$e"; done; echo "" ;;
        add)
            unset ARG_limit ARG_selector 2>/dev/null || true; parse_args "$@"
            _ml_domain_ok "$d" || { error "cipi mailer domain add example.com  — the domain of the addresses mail is sent from"; exit 1; }
            _ml_has_domain "$d" && { error "'${d}' is here already: cipi mailer domain show ${d}"; exit 1; }
            local sel="${ARG_selector:-cipi}" lim="${ARG_limit:-0}"
            [[ "$sel" =~ ^[a-z0-9]{1,32}$ ]] || { error "--selector is a short name: cipi, mail, s1"; exit 1; }
            [[ "$lim" =~ ^[0-9]{1,7}$ ]] || { error "--limit is how many messages a day (0 or none: no limit)"; exit 1; }
            install -d -m 750 "${MAILER_DKIM}/keys/${d}"
            opendkim-genkey -b 2048 -d "$d" -s "$sel" -D "${MAILER_DKIM}/keys/${d}" >/dev/null 2>&1 || { rmdir "${MAILER_DKIM}/keys/${d}" 2>/dev/null; error "The DKIM key could not be made (opendkim-genkey)"; exit 1; }
            chown -R opendkim "${MAILER_DKIM}/keys/${d}" 2>/dev/null || true; chmod 600 "${MAILER_DKIM}/keys/${d}/${sel}.private"
            local u="smtp@${d}" pw; pw=$(_ml_set_password "$u") || { rm -rf "${MAILER_DKIM:?}/keys/${d}"; error "The user could not be made (saslpasswd2)"; exit 1; }
            jq -c --arg d "$d" --arg sel "$sel" --argjson l "$((10#$lim))" --arg u "$u" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '.domains[$d] = {selector: $sel, limit: $l, created_at: $t} | .users[$u] = {limit: 0, created_at: $t}' <<< "$s" | _ml_save
            _ml_apply || warn "Saved, but the services did not reload: cipi mailer status"
            log_action "MAILER: domain ${d} added"
            declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi Mailer: domain ${d} added on $(hostname)" "Mail can be sent for ${d} through this server once its DNS records are published.\n\nServer: $(hostname)" mailer_config || true
            # --json: the records to publish and the first user's credentials, once — for the panel, which shows them and keeps none.
            if _ml_is_json "$@"; then jq -n --arg d "$d" --arg sel "$sel" --argjson l "$((10#$lim))" --argjson r "$(mailer_domain_records_json "$d")" --arg u "$u" --arg p "$pw" --argjson st "$(_ml_state)" '{domain: $d, selector: $sel, limit: $l, records: $r, user: {user: $u, password: $p, host: $st.hostname, port: $st.port, implicit: $st.implicit}}'; return 0; fi
            success "'${d}' can send through this server — once these records are in its DNS:"
            mailer_domain_records_json "$d" | jq -r '.[] | select(.record != null) | "    \(.record.name).  \(.record.type)  \(.record.value)"'
            _ml_creds_show "$u" "$pw" ;;
        show)
            _ml_has_domain "$d" || { error "No domain '${d}' — cipi mailer domain list"; exit 1; }
            local r; r=$(mailer_domain_records_json "$d")
            if _ml_is_json "$@"; then jq -n --arg d "$d" --argjson dom "$(jq -c --arg d "$d" '.domains[$d]' <<< "$s")" --argjson r "$r" --argjson u "$(jq -c --arg d "$d" '[.users // {} | keys[] | select(endswith("@" + $d))]' <<< "$s")" '{domain: $d, selector: $dom.selector, limit: $dom.limit, users: $u, records: $r, ready: all($r[]; .status != "fail")}'; return 0; fi
            _ml_check "$d" ;;
        limit)
            _ml_has_domain "$d" || { error "No domain '${d}'"; exit 1; }
            local n="${2:-}"; [[ "$n" == none ]] && n=0; [[ "$n" =~ ^[0-9]{1,7}$ ]] || { error "cipi mailer domain limit ${d} 5000  (none: no limit)"; exit 1; }
            jq -c --arg d "$d" --argjson l "$((10#$n))" '.domains[$d].limit = $l' <<< "$s" | _ml_save; _ml_write_maps
            success "'${d}': $([[ "$n" == 0 ]] && echo "no daily limit" || echo "${n} messages a day")" ;;
        rotate)
            _ml_has_domain "$d" || { error "No domain '${d}'"; exit 1; }
            local old new; old=$(jq -r --arg d "$d" '.domains[$d].selector' <<< "$s"); new="c$(date +%Y%m%d)"; [[ "$new" != "$old" ]] || new="${new}b"
            opendkim-genkey -b 2048 -d "$d" -s "$new" -D "${MAILER_DKIM}/keys/${d}" >/dev/null 2>&1 || { error "The new key could not be made"; exit 1; }
            chown -R opendkim "${MAILER_DKIM}/keys/${d}" 2>/dev/null || true; chmod 600 "${MAILER_DKIM}/keys/${d}/${new}.private"
            jq -c --arg d "$d" --arg sel "$new" '.domains[$d].selector = $sel' <<< "$s" | _ml_save; _ml_apply || true
            log_action "MAILER: DKIM key of ${d} rotated (${old} → ${new})"
            if _ml_is_json "$@"; then jq -n --arg d "$d" --arg sel "$new" --arg old "$old" --argjson r "$(mailer_domain_records_json "$d")" '{domain: $d, selector: $sel, previous_selector: $old, records: $r}'; return 0; fi
            success "'${d}' is signed with a new key (${new}). Publish its record now; the old one (${old}._domainkey) can go in a few days:"
            mailer_domain_records_json "$d" | jq -r '.[] | select(.id == "dkim") | "    \(.record.name).  \(.record.type)  \(.record.value)"' ;;
        remove|rm|delete)
            _ml_has_domain "$d" || { error "No domain '${d}'"; exit 1; }
            [[ " $* " == *" --yes "* ]] || { [[ -t 0 ]] && confirm "Remove '${d}', its users and its DKIM key?"; } || { [[ -t 0 ]] && { info "Left as it is"; return 0; }; error "Removes '${d}', its users and its DKIM key: --yes to go ahead"; exit 1; }
            local u; for u in $(jq -r --arg d "$d" '.users // {} | keys[] | select(endswith("@" + $d))' <<< "$s"); do saslpasswd2 -f "$MAILER_SASLDB" -d -u "$d" "${u%@*}" >/dev/null 2>&1 || true; done
            rm -rf "${MAILER_DKIM:?}/keys/${d}"
            jq -c --arg d "$d" 'del(.domains[$d]) | .users |= with_entries(select(.key | endswith("@" + $d) | not))' <<< "$s" | _ml_save; _ml_apply || true
            log_action "MAILER: domain ${d} removed"
            success "'${d}' is removed: its users can no longer sign in, and nothing is signed for it" ;;
        *) error "Use: cipi mailer domain add <domain> | remove <domain> | list | show <domain> | limit <domain> <n|none> | rotate <domain>"; exit 1 ;;
    esac
}

_ml_user() {
    _ml_need; local act="${1:-list}"; [[ "$act" == --* ]] && act=list || { shift || true; }
    local u="${1:-}"; u="${u,,}"; local s pw; s=$(_ml_state)
    case "$act" in
        list|ls)
            local usage; usage=$(python3 -I "$MAILER_PY" usage "${MAILER_DATA}/limits.json" "${MAILER_DATA}/limits.sqlite" 2>/dev/null || echo '{"users":{}}')
            local j; j=$(jq -c --argjson u "$usage" '[.users // {} | to_entries[] | {user: .key, domain: (.key | split("@")[1]), limit: (.value.limit // 0), sent_today: ($u.users[.key] // 0), created_at: .value.created_at}]' <<< "$s")
            if _ml_is_json "$@"; then jq -n --argjson u "$j" '{users: $u}'; return 0; fi
            echo ""; printf "  %-40s %-9s %s\n" "USER" "TODAY" "A DAY"; jq -r '.[] | [.user, (.sent_today | tostring), (if .limit == 0 then "the domain'"'"'s" else (.limit | tostring) end)] | @tsv' <<< "$j" | while IFS=$'\t' read -r a b c; do printf "  %-40s %-9s %s\n" "$a" "$b" "$c"; done; echo "" ;;
        add|password)
            unset ARG_limit 2>/dev/null || true; parse_args "$@"
            _ml_user_ok "$u" || { error "cipi mailer user ${act} newsletter@example.com"; exit 1; }
            _ml_has_domain "${u#*@}" || { error "'${u#*@}' is not a domain of this service: cipi mailer domain add ${u#*@}"; exit 1; }
            if [[ "$act" == add ]]; then _ml_has_user "$u" && { error "'${u}' exists: cipi mailer user password ${u} for a new password"; exit 1; }
            else _ml_has_user "$u" || { error "No user '${u}'"; exit 1; }; fi
            local lim="${ARG_limit:-$(jq -r --arg u "$u" '.users[$u].limit // 0' <<< "$s")}"; [[ "$lim" =~ ^[0-9]{1,7}$ ]] || { error "--limit is how many messages a day"; exit 1; }
            pw=$(_ml_set_password "$u") || { error "The password could not be set (saslpasswd2)"; exit 1; }
            jq -c --arg u "$u" --argjson l "$((10#$lim))" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '.users[$u] = ((.users[$u] // {created_at: $t}) + {limit: $l})' <<< "$s" | _ml_save; _ml_write_maps; _ml_reload || true
            log_action "MAILER: user ${u} $([[ "$act" == add ]] && echo added || echo "given a new password")"
            if _ml_is_json "$@"; then jq -n --arg u "$u" --arg p "$pw" --argjson s "$(_ml_state)" '{user: $u, password: $p, host: $s.hostname, port: $s.port, implicit: $s.implicit}'; return 0; fi
            success "'${u}' $([[ "$act" == add ]] && echo "can sign in" || echo "has a new password — the old one no longer works")"; _ml_creds_show "$u" "$pw" ;;
        remove|rm|delete)
            _ml_has_user "$u" || { error "No user '${u}'"; exit 1; }
            saslpasswd2 -f "$MAILER_SASLDB" -d -u "${u#*@}" "${u%@*}" >/dev/null 2>&1 || true
            jq -c --arg u "$u" 'del(.users[$u])' <<< "$s" | _ml_save; _ml_write_maps; _ml_reload || true
            log_action "MAILER: user ${u} removed"; success "'${u}' can no longer sign in" ;;
        *) error "Use: cipi mailer user add <user@domain> [--limit=] | password <user@domain> | remove <user@domain> | list"; exit 1 ;;
    esac
}

_ml_relay() {
    _ml_need; local host="${1:-}"; shift || true
    unset ARG_port ARG_user ARG_password_stdin 2>/dev/null || true; parse_args "$@"
    local s; s=$(_ml_state)
    if [[ "$host" == off ]]; then
        : > "${MAILER_PF}/cipi-relay-pass"; jq -c 'del(.relay)' <<< "$s" | _ml_save; _ml_apply || true
        log_action "MAILER: relay off"; success "Mail leaves from this server itself again, on the recipients' port 25 — cipi mailer check"; return 0
    fi
    _ml_domain_ok "${host,,}" || { error "cipi mailer relay smtp.provider.com --port=587 --user=<user> --password-stdin"; exit 1; }
    local port="${ARG_port:-587}" user="${ARG_user:-}" pw=""
    [[ "$port" =~ ^[0-9]{2,5}$ ]] || { error "--port is the relay's port: 587, 2525, 465"; exit 1; }
    [[ "$user" =~ ^[^[:space:]:]{1,200}$ ]] || { error "--user is the user name the relay gave"; exit 1; }
    # The password is read, never an argument: a command line is seen by every user of the server.
    if [[ "${ARG_password_stdin:-}" == true || ! -t 0 ]]; then IFS= read -r pw || true; else read -r -s -p "  Password of ${user} at ${host}: " pw; echo ""; fi
    [[ -n "$pw" && "$pw" != *$'\n'* ]] || { error "No password given (on standard input: --password-stdin)"; exit 1; }
    printf '[%s]:%s %s:%s\n' "${host,,}" "$port" "$user" "$pw" > "${MAILER_PF}/cipi-relay-pass"; chmod 600 "${MAILER_PF}/cipi-relay-pass"
    jq -c --arg h "${host,,}" --argjson p "$((10#$port))" --arg u "$user" '.relay = {host: $h, port: $p, user: $u}' <<< "$s" | _ml_save
    _ml_apply || { error "Postfix refused the relay's settings"; exit 1; }
    log_action "MAILER: relay ${host}:${port} (user ${user})"
    success "Mail leaves through ${host}:${port}, signed here first. This server's own port 25 is no longer needed."
    echo -e "  ${DIM}Each domain's SPF has to name what ${host} says (its include:), not this server: cipi mailer check.${NC}"
}

_ml_test() {
    _ml_need; local from="${1:-}" to="${2:-}"
    _ml_user_ok "${from,,}" && _ml_has_domain "${from#*@}" || { error "cipi mailer test hello@<a domain of this service> you@example.net"; exit 1; }
    [[ "$to" =~ ^[^[:space:]@]{1,64}@[A-Za-z0-9.-]{3,253}$ ]] || { error "'${to}' is not an address"; exit 1; }
    local id out
    out=$(printf 'From: %s\nTo: %s\nSubject: Cipi Mailer test from %s\nDate: %s\nMessage-ID: <%s@%s>\n\nThis is a test message sent through Cipi Mailer on %s.\nIf it reached your inbox — not the spam folder — the domain is set up well.\n' \
        "$from" "$to" "$(_ml_get '.hostname')" "$(date -R)" "$(openssl rand -hex 12)" "${from#*@}" "$(hostname)" | sendmail -C "$MAILER_PF" -f "$from" -v -- "$to" 2>&1) || { error "The message was not taken: $(head -c 200 <<< "$out")"; exit 1; }
    sleep "${MAILER_TEST_WAIT:-4}"
    local row; row=$(python3 -I "$MAILER_PY" log "$MAILER_LOG" --lines=50 --hours=1 2>/dev/null | jq -c --arg t "${to,,}" '[.deliveries[] | select(.to == $t)] | first // null')
    if _ml_is_json "$@"; then jq -n --arg f "$from" --arg t "$to" --argjson r "${row:-null}" '{from: $f, to: $t, delivery: $r}'; return 0; fi
    case "$(jq -r '.status // "queued"' <<< "${row:-null}")" in
        sent) success "Delivered to ${to}'s server: $(jq -r '.detail' <<< "$row" | head -c 120)"; echo -e "  ${DIM}Open it and look at its headers: dkim=pass, spf=pass, dmarc=pass is what a good setup shows.${NC}" ;;
        deferred|bounced) warn "Not delivered ($(jq -r '.status' <<< "$row")): $(jq -r '.detail' <<< "$row" | head -c 200)"; echo -e "  ${DIM}cipi mailer check${NC}" ;;
        *) info "Taken, and still on its way: cipi mailer log" ;;
    esac
}

_ml_queue() {
    _ml_need; local act="${1:-list}"; [[ "$act" == --* ]] && act=list || { shift || true; }
    case "$act" in
        list|ls)
            local j; j=$(postqueue -c "$MAILER_PF" -j 2>/dev/null | jq -sc '[.[] | {id: .queue_id, queue: .queue_name, at: .arrival_time, size: .message_size, from: .sender, to: [.recipients[]?.address], reason: (.recipients[0].delay_reason // null)}]' 2>/dev/null || echo '[]')
            if _ml_is_json "$@"; then jq -n --argjson q "$j" '{count: ($q | length), messages: $q}'; return 0; fi
            [[ "$(jq 'length' <<< "$j")" != 0 ]] || { echo -e "\n  The queue is empty.\n"; return 0; }
            echo ""; jq -r '.[] | "  \(.id)  \(.from) → \(.to | join(", "))\n      \(.reason // "waiting")"' <<< "$j"; echo "" ;;
        flush) postqueue -c "$MAILER_PF" -f >/dev/null 2>&1 || true; success "Every waiting message is tried again now" ;;
        delete)
            local id="${1:-}"; [[ "$id" == --all ]] && id=ALL
            [[ "$id" == ALL || "$id" =~ ^[0-9A-Za-z]{6,20}$ ]] || { error "cipi mailer queue delete <id> | --all"; exit 1; }
            postsuper -c "$MAILER_PF" -d "$id" >/dev/null 2>&1 || { error "Nothing deleted"; exit 1; }
            log_action "MAILER: queue delete ${id}"; success "Deleted from the queue: $([[ "$id" == ALL ]] && echo "everything" || echo "$id")" ;;
        *) error "Use: cipi mailer queue [list] | flush | delete <id>|--all"; exit 1 ;;
    esac
}

_ml_log() {
    _ml_need; unset ARG_lines ARG_domain ARG_hours 2>/dev/null || true; parse_args "$@"
    [[ "${ARG_lines:-100}" =~ ^[0-9]{1,4}$ && "${ARG_hours:-24}" =~ ^[0-9]{1,3}$ ]] || { error "--lines and --hours are numbers"; exit 1; }
    [[ -z "${ARG_domain:-}" ]] || _ml_domain_ok "${ARG_domain,,}" || { error "--domain is a domain"; exit 1; }
    local files=("$MAILER_LOG"); [[ -f "${MAILER_LOG}.1" ]] && files=("${MAILER_LOG}.1" "$MAILER_LOG")
    local j; j=$(python3 -I "$MAILER_PY" log "${files[@]}" "--lines=${ARG_lines:-100}" "--hours=${ARG_hours:-24}" ${ARG_domain:+"--domain=${ARG_domain,,}"} 2>/dev/null) || j='{"totals":{},"domains":{},"deliveries":[]}'
    if _ml_is_json "$@"; then jq . <<< "$j"; return 0; fi
    echo -e "\n  Last $(jq -r '.hours' <<< "$j")h: $(jq -r '.totals | "\(.sent) sent, \(.deferred) deferred, \(.bounced) bounced"' <<< "$j")\n"
    jq -r '.deliveries[] | "  \(.at | localtime | strftime("%m-%d %H:%M:%S"))  \(.status | ascii_upcase)  \(.from) → \(.to)  \(.detail[0:90])"' <<< "$j"; echo ""
}

mailer_status_json() {
    local s running=false q=0 usage; s=$(_ml_state)
    if mailer_installed; then
        postfix -c "$MAILER_PF" status >/dev/null 2>&1 && running=true
        q=$(postqueue -c "$MAILER_PF" -j 2>/dev/null | grep -c . || true)
    fi
    usage=$(python3 -I "$MAILER_PY" usage "${MAILER_DATA}/limits.json" "${MAILER_DATA}/limits.sqlite" 2>/dev/null || echo '{"users":{},"domains":{}}')
    jq -n --argjson s "$s" --argjson r "$running" --argjson q "${q:-0}" --argjson u "$usage" --arg ip "$(_ml_ip)" '
        {installed: ($s.hostname != null), enabled: ($s.enabled // false), running: $r, hostname: ($s.hostname // null), ip: (if $ip == "" then null else $ip end),
         port: ($s.port // null), implicit: ($s.implicit // null), access: ($s.access // []), relay: (if $s.relay then {host: $s.relay.host, port: $s.relay.port, user: $s.relay.user} else null end),
         domains: ($s.domains // {} | length), users: ($s.users // {} | length), queue: $q, sent_today: ([$u.domains[]?] | add // 0), since: ($s.since // null)}'
}

_ml_status() {
    local j; j=$(mailer_status_json)
    if _ml_is_json "$@"; then jq . <<< "$j"; return 0; fi
    echo ""
    if [[ "$(jq -r '.installed' <<< "$j")" != true ]]; then
        echo -e "  Cipi Mailer is not installed: an SMTP service to send mail through, for your domains."
        echo -e "  ${DIM}cipi mailer check — can this server deliver? — then cipi mailer install --hostname=mail.example.com [--port=587]${NC}\n"; return 0
    fi
    echo -e "  Cipi Mailer is $(jq -r 'if .enabled and .running then "'"${GREEN}on${NC}"'" elif .enabled then "'"${RED}on, and Postfix is not running${NC}"'" else "'"${BOLD}off${NC}"'" end' <<< "$j"): $(jq -r '.hostname' <<< "$j")"
    printf "  %-10s %s\n" "Sign-in" "port $(jq -r '(.port | tostring) + " (STARTTLS)" + (if .implicit then ", " + (.implicit | tostring) + " (TLS)" else "" end) + " — " + (if (.access | length) == 0 then "open to everyone" else "from " + (.access | join(", ")) end)' <<< "$j")" \
        "Out" "$(jq -r 'if .relay then "through " + .relay.host + ":" + (.relay.port | tostring) else "from this server, to the recipients'"'"' port 25" end' <<< "$j")" \
        "Domains" "$(jq -r '"\(.domains), \(.users) user(s)"' <<< "$j")" "Today" "$(jq -r '"\(.sent_today) message(s); \(.queue) waiting"' <<< "$j")"
    echo -e "\n  ${DIM}cipi mailer check · domain list · user list · log · queue${NC}\n"
}

_ml_tls() {
    _ml_need; local h; h=$(_ml_get '.hostname')
    command -v certbot >/dev/null 2>&1 || { error "certbot is not on this server"; exit 1; }
    step "Asking Let's Encrypt for a certificate for ${h}..."
    certbot certonly --nginx -d "$h" --non-interactive --agree-tos --register-unsafely-without-email --deploy-hook "postfix reload" >/dev/null 2>&1 \
        || { error "No certificate: ${h} has to point to this server, and port 80 has to answer (cipi mailer check)"; exit 1; }
    _ml_apply || true; log_action "MAILER: certificate for ${h}"
    success "${h} has a Let's Encrypt certificate; it renews by itself and Postfix reloads when it does"
}

_ml_power() {   # on|off
    _ml_need; _ml_state | jq -c --argjson e "$([[ "$1" == on ]] && echo true || echo false)" '.enabled = $e' | _ml_save; _ml_apply || true
    log_action "MAILER: $1"; [[ "$1" == on ]] && success "Cipi Mailer takes mail again" || success "Cipi Mailer takes no mail: its ports are closed. What is in the queue is still delivered; domains, users and keys are kept"
}

_ml_uninstall() {
    _ml_need
    [[ " $* " == *" --yes "* ]] || { [[ -t 0 ]] && confirm "Remove Cipi Mailer, with every domain, user and DKIM key?"; } || { [[ -t 0 ]] && { info "Left as it is"; return 0; }; error "Removes the service, every domain, user and DKIM key: --yes to go ahead"; exit 1; }
    _ml_state | jq -c '.enabled = false' | _ml_save; _ml_firewall || true
    if [[ -z "${MAILER_NO_PACKAGES:-}" ]]; then systemctl disable --now postfix opendkim >/dev/null 2>&1 || true; DEBIAN_FRONTEND=noninteractive apt-get purge -y -q postfix opendkim opendkim-tools >/dev/null 2>&1 || true
    else postfix -c "$MAILER_PF" stop >/dev/null 2>&1 || true; local dp; dp=$(cat "${MAILER_DKIM}/opendkim.pid" 2>/dev/null || true); [[ "$dp" =~ ^[0-9]+$ ]] && kill "$dp" 2>/dev/null || true; fi
    rm -rf "$(dirname "$MAILER_POLICY_PY")"; rm -rf "${MAILER_DKIM:?}/keys" "${MAILER_DKIM}/key.table" "${MAILER_DKIM}/signing.table" "$MAILER_SASLDB" "${MAILER_PF}/cipi-relay-pass" "${MAILER_PF}/cipi-sender-login" "${MAILER_DATA:?}" "$MAILER_F2B"
    echo '{}' | _ml_save
    log_action "MAILER: uninstalled"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi Mailer removed from $(hostname)" "The SMTP service, its domains, users and DKIM keys were removed." mailer_config || true
    success "Cipi Mailer is removed. The DNS records of its domains can go too (SPF's ip4:, the DKIM key)."
}

mailer_command() {
    local sub="${1:-status}"; [[ "$sub" == --* ]] && sub=status || { shift || true; }
    case "$sub" in
        status) _ml_status "$@" ;;
        check) _ml_check "$@" ;;
        install) _ml_install "$@" ;;
        port) _ml_port "$@" ;;
        access) _ml_access "$@" ;;
        domain|domains) _ml_domain "$@" ;;
        user|users) _ml_user "$@" ;;
        relay) _ml_relay "$@" ;;
        test) _ml_test "$@" ;;
        queue) _ml_queue "$@" ;;
        log|logs) _ml_log "$@" ;;
        tls) _ml_tls ;;
        on|off) _ml_power "$sub" ;;
        uninstall) _ml_uninstall "$@" ;;
        *) error "Use: cipi mailer [status] | check [<domain>] | install --hostname=… | port <n> | access open|<ip>… | domain … | user … | relay … | test <from> <to> | queue | log | tls | on | off | uninstall"; exit 1 ;;
    esac
}
