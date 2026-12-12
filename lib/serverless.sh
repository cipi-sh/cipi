#!/bin/bash
#############################################
# Cipi — Lambda for a Laravel app (Bref), driven from the server
#
#   cipi serverless setup [--nat=instance|gateway]    once per server: network, proxy, bucket
#   cipi serverless enable <app> --mode=offload --routes=/pdf/,/exports/ [--memory=] [--timeout=] [--concurrency=]
#   cipi serverless enable <app> --mode=primary [--assets=build,favicon.ico] [--routes-vps=/exports/] [--origin=<host>]
#   cipi serverless disable <app>                     functions, routes, secrets and CDN removed; the app stays on EC2
#   cipi serverless deploy <app> [--force]            the release that is live on EC2, to Lambda
#   cipi serverless status [<app>] [--json]
#   cipi serverless doctor <app> [--json]
#   cipi serverless env sync <app>                    .env → SSM, new cold starts read it
#   cipi serverless logs <app> [--since=1h] [--follow] [--function=web|artisan]
#   cipi serverless run <app> -- <artisan arguments>
#   cipi serverless cutover <app>                     primary: checks, then the DNS records for CloudFront
#   cipi serverless failback <app>                    primary: the DNS records back to this server
#   cipi serverless eject <app>                       a serverless.yml for plain Bref
#   cipi serverless uninstall                         refused while an app uses Lambda
#
# And from cipi.yml (lib/yml.sh): serverless.mode, .web, .offload.routes, .primary.
#
# How it fits together:
#   - The app keeps running on EC2 exactly as before: same release, same
#     database, same Valkey, same workers and scheduler. Lambda runs the same
#     release with Bref's FPM runtime, deployed by Cipi with the AWS CLI —
#     no Node tool runs as root with the app's code.
#   - offload: nginx sends the app's chosen prefixes to a local signing proxy
#     (cipi-lambda-proxy, a socket only nginx can open), which invokes the
#     function through the Lambda API with an invoke-only IAM user.
#   - primary: CloudFront → API Gateway → the function; the assets from S3;
#     some prefixes, and Let's Encrypt, back to nginx on EC2. DNS moves with
#     cutover and back with failback: EC2 always has the current release.
#   - The functions run in a private subnet of the server's VPC. The database
#     and Valkey are reached on the server's private address through
#     systemd-socket-proxyd (nothing changes in their configuration), open
#     only to the functions' subnet. Outbound traffic goes through this
#     server (NAT, the default) or a NAT gateway.
#   - Secrets: the app's .env, as Laravel reads it, goes to SSM Parameter
#     Store (SecureString, /cipi/<app>/<KEY>); the function's environment
#     holds bref-ssm: references, resolved by bref/secrets-loader at cold
#     start. Settings that are never secrets stay inline.
#   - Each deploy publishes a version and moves the alias "live" to it once
#     the version answers; a release deployed before keeps its version, so
#     a rollback on EC2 moves the alias back without building anything.
#   - IAM: every role and user Cipi creates carries the cipi-app-boundary.
#     The function's role reads its own parameters, writes its own logs and
#     gets the app's SES and S3 if they are on (cipi aws).
#############################################

# shellcheck source=/dev/null
declare -f _aws_cfg >/dev/null 2>&1 || source "${CIPI_LIB}/aws.sh"

[[ -z "${SLS_CFG:-}" ]]       && readonly SLS_CFG="serverless.json"
[[ -z "${SLS_ETC:-}" ]]       && readonly SLS_ETC="/etc/cipi-lambda"
[[ -z "${SLS_VAR:-}" ]]       && readonly SLS_VAR="/var/lib/cipi-lambda"
[[ -z "${SLS_BIN:-}" ]]       && readonly SLS_BIN="/usr/local/lib/cipi-lambda"
[[ -z "${SLS_SOCK:-}" ]]      && readonly SLS_SOCK="/run/cipi-lambda.sock"
[[ -z "${SLS_PACKAGE_CA:-}" ]] && readonly SLS_PACKAGE_CA=".cipi-rds-ca.pem"   # the RDS certificate authorities, in the package
[[ -z "${SLS_UNITS:-}" ]]     && readonly SLS_UNITS="/etc/systemd/system"
[[ -z "${SLS_SUDOERS:-}" ]]   && readonly SLS_SUDOERS="/etc/sudoers.d"
[[ -z "${SLS_SYSCTL:-}" ]]    && readonly SLS_SYSCTL="/etc/sysctl.d/60-cipi-lambda-nat.conf"
[[ -z "${SLS_USER:-}" ]]      && readonly SLS_USER="cipi-lambda"
[[ -z "${SLS_HOME:-}" ]]      && readonly SLS_HOME="/home"
[[ -z "${SLS_SOCKET_PROXYD:-}" ]] && readonly SLS_SOCKET_PROXYD="/usr/lib/systemd/systemd-socket-proxyd"
[[ -z "${SLS_BREF_ACCOUNT:-}" ]]  && readonly SLS_BREF_ACCOUNT="873528684822"
[[ -z "${SLS_NAT_BEGIN:-}" ]] && readonly SLS_NAT_BEGIN="# BEGIN Cipi Lambda NAT"
[[ -z "${SLS_NAT_END:-}" ]]   && readonly SLS_NAT_END="# END Cipi Lambda NAT"
[[ -z "${SLS_KEEP_VERSIONS:-}" ]] && readonly SLS_KEEP_VERSIONS=5

# ── Small checks ─────────────────────────────────────────────

_sls_py()     { python3 -I "${CIPI_LIB}/cipi-serverless.py" "$@"; }
_sls_proxy_py() { python3 -I "${CIPI_LIB}/cipi-lambda-proxy.py" "$@"; }
_sls_cfg()    { vault_read "$SLS_CFG" 2>/dev/null || echo '{}'; }
_sls_ready()  { [[ -n "$(_sls_cfg | jq -r '.subnet // empty' 2>/dev/null)" ]]; }
_sls_now()    { date -u +%Y-%m-%dT%H:%M:%SZ; }

_sls_cfg_update() {   # <jq filter> [jq args…]
    local f="$1"; shift
    _sls_cfg | jq "$@" "$f" | vault_write "$SLS_CFG"
}

_sls_state() { vault_read apps.json | jq -c --arg a "$1" '.[$a].serverless // {}'; }
_sls_enabled() { [[ -n "$(vault_read apps.json 2>/dev/null | jq -r --arg a "${1:-}" '.[$a].serverless.mode // empty' 2>/dev/null)" ]]; }

_sls_state_update() {   # <app> <jq filter on .serverless> [jq args…]
    local app="$1" f="$2"; shift 2
    vault_read apps.json \
        | jq --arg __a "$app" "$@" ".[\$__a].serverless |= ((. // {}) | ${f}) | if (.[\$__a].serverless == {}) then del(.[\$__a].serverless) else . end" \
        | vault_write apps.json || return 1
    ensure_apps_json_api_access
}

_sls_apps() { vault_read apps.json | jq -r 'to_entries[] | select((.value.serverless.mode // "") != "") | .key'; }

_sls_fn()   { printf 'cipi-%s-%s' "$1" "${2:-web}"; }
_sls_role() { printf 'cipi-%s-lambda' "$1"; }
_sls_group() { printf '/aws/lambda/%s' "$(_sls_fn "$1" "${2:-web}")"; }
_sls_ssm_prefix() { printf '/cipi/%s/' "$1"; }
_sls_invoke_user() { printf 'cipi-lambda-%s' "$1"; }

# aws … for what lives in us-east-1 whatever the server's region: ACM
# certificates for CloudFront, and CloudFront itself.
_sls_global() { AWS_PAGER="" aws --region us-east-1 --output json "$@"; }

_sls_global_run() {   # <what> <aws args…>
    local what="$1"; shift
    local out errf rc=0
    errf=$(mktemp) || return 1
    out=$(_sls_global "$@" 2>"$errf") || rc=$?
    if (( rc != 0 )); then
        error "${what}: $(tr '\n' ' ' < "$errf" | sed -e 's/  */ /g' -e 's/^ //' | cut -c1-500)$(_sls_denied_hint "$errf")"
        rm -f "$errf"; return 1
    fi
    rm -f "$errf"
    printf '%s' "$out"
}

# An AccessDenied from a policy older than this Cipi says what to do.
_sls_denied_hint() {   # <file with the error>
    grep -qiE 'AccessDenied|UnauthorizedOperation|not authorized' "$1" 2>/dev/null || return 0
    printf ' — the instance role may have the policies of an older Cipi: sudo cipi aws policy prints the current ones (cipi-server-lambda, cipi-app-boundary)'
}

_sls_run() {   # <what> <aws args…> — like _aws_run, with the hint
    local what="$1"; shift
    local out errf rc=0
    errf=$(mktemp) || return 1
    out=$(_aws "$@" 2>"$errf") || rc=$?
    if (( rc != 0 )); then
        error "${what}: $(tr '\n' ' ' < "$errf" | sed -e 's/  */ /g' -e 's/^ //' | cut -c1-500)$(_sls_denied_hint "$errf")"
        rm -f "$errf"; return 1
    fi
    rm -f "$errf"
    printf '%s' "$out"
}

_sls_need_ready() {
    _aws_need_installed
    _sls_ready && return 0
    error "Lambda is not set up on this server — run: sudo cipi serverless setup"
    exit 1
}

_sls_refuse_panel() {   # <what>
    if [[ "${SUDO_USER:-}" == "www-data" ]]; then
        error "${1} is done at the server's shell, not from the panel: sudo cipi serverless …"
        exit 1
    fi
}

# The tags every resource Cipi creates for Lambda carries.
_sls_instance_id() { _aws_cfg | jq -r '.instance // empty'; }
_sls_tags_json() {   # [<app>] — for --tags of lambda, logs, apigateway: {"k":"v"}
    jq -nc --arg i "$(_sls_instance_id)" --arg h "$(hostname)" --arg a "${1:-}" \
        '{"cipi:server": $i, "cipi:host": $h} + (if $a == "" then {} else {"cipi:app": $a} end)'
}
_sls_tagspec() {   # <resource type> <name> — for --tag-specifications of ec2
    jq -nc --arg t "$1" --arg n "$2" --arg i "$(_sls_instance_id)" --arg h "$(hostname)" \
        '[{ResourceType: $t, Tags: [{Key: "Name", Value: $n}, {Key: "cipi:server", Value: $i}, {Key: "cipi:host", Value: $h}]}]'
}

# A PHP version Bref has a layer for: 8.2 or later, and — once the release
# has Bref — a php-XY entry in its vendor/bref/bref/layers.json. The list
# lives in Bref, not here: a new PHP works as soon as Bref ships its layer.
_sls_php_ok() {   # <php> [<release dir>]
    local php="$1" rel="${2:-}" f
    [[ "$php" =~ ^8\.([0-9]+)$ ]] && (( BASH_REMATCH[1] >= 2 )) || return 1
    f="${rel}/vendor/bref/bref/layers.json"
    [[ -n "$rel" && -f "$f" ]] || return 0
    jq -e --arg n "php-${php//./}" 'has($n)' "$f" >/dev/null 2>&1
}

# The app: Laravel, a PHP version Bref has, a release on disk.
_sls_need_app() {   # <app>
    local app="${1:-}" php rel
    _aws_app_ok "$app" && app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    if [[ "$(app_kind "$app")" != "laravel" ]]; then
        error "'${app}' is a $(app_kind "$app") app — Lambda (Bref) is for Laravel apps"
        exit 1
    fi
    php=$(app_get "$app" php)
    rel=$(_sls_release_dir "$app" 2>/dev/null) || rel=""
    if ! _sls_php_ok "$php" "$rel"; then
        error "'${app}' runs PHP ${php:-?}: Bref has no layer for it (vendor/bref/bref/layers.json) — sudo cipi app edit ${app} --php=8.4"
        exit 1
    fi
}

_sls_release_dir() {   # <app> — the release that is live on EC2
    local d="${SLS_HOME}/${1}/current"
    [[ -L "$d" || -d "$d" ]] || return 1
    readlink -f "$d"
}

# ── The code of the app ──────────────────────────────────────

# What the release needs for Lambda, before anything is created. One line
# per problem on stdout; nothing when it is ready.
_sls_code_problems() {   # <app> <release dir>
    local app="$1" rel="$2" lock="${2}/composer.lock" v
    if [[ ! -f "$lock" ]]; then
        echo "no composer.lock in the release (${rel})"
        return 0
    fi
    _pkg_v() { jq -r --arg p "$1" '[(.packages // [])[] | select(.name == $p) | .version][0] // empty' "$lock" 2>/dev/null; }
    v=$(_pkg_v bref/bref)
    if [[ -z "$v" ]]; then echo "bref/bref is not installed: composer require bref/bref bref/laravel-bridge bref/secrets-loader"
    elif [[ ! "${v#v}" =~ ^3\. ]]; then echo "bref/bref ${v} is installed: Cipi deploys Bref 3 — composer require bref/bref:^3 bref/laravel-bridge:^3"; fi
    [[ -n "$(_pkg_v bref/laravel-bridge)" ]] || echo "bref/laravel-bridge is not installed: composer require bref/laravel-bridge"
    [[ -n "$(_pkg_v bref/secrets-loader)" ]] || echo "bref/secrets-loader is not installed (the secrets come from SSM): composer require bref/secrets-loader"
    [[ -f "${rel}/vendor/bref/bref/layers.json" ]] || echo "vendor/bref/bref/layers.json is missing in the release: deploy after composer require bref/bref"
    return 0
}

# The layer of Bref for this PHP, region and architecture.
_sls_layer() {   # <release dir> <php> <arch>
    local rel="$1" php="$2" arch="$3" name region ver
    name="php-${php//./}"
    [[ "$arch" == "arm64" ]] && name="arm-${name}"
    region=$(_aws_region)
    ver=$(jq -r --arg n "$name" --arg r "$region" '.[$n][$r] // empty' "${rel}/vendor/bref/bref/layers.json" 2>/dev/null)
    [[ "$ver" =~ ^[0-9]+$ ]] || return 1
    printf 'arn:aws:lambda:%s:%s:layer:%s:%s' "$region" "$SLS_BREF_ACCOUNT" "$name" "$ver"
}

# Bref's extensions that are installed but off: on for what the app uses.
_sls_extensions() {   # <release dir> <env values json>
    local rel="$1" vals="$2" req="" e out=()
    req=$( { jq -r '[(.packages // [])[] | (.require // {}) | keys[]] | .[]' "${rel}/composer.lock" 2>/dev/null
             jq -r '(.require // {}) | keys[]' "${rel}/composer.json" 2>/dev/null; } | sort -u)
    for e in intl apcu; do grep -qx "ext-${e}" <<< "$req" && out+=("$e"); done
    if [[ "$(jq -r '.REDIS_CLIENT // "phpredis"' <<< "$vals")" != "predis" && -n "$(jq -r '.REDIS_HOST // empty' <<< "$vals")" ]] \
       || grep -qx "ext-redis" <<< "$req"; then
        out+=(redis)
    fi
    local IFS=,
    printf '%s' "${out[*]}"
}

# The .env of the release as Laravel reads it (quotes, ${VAR}), as JSON —
# read by the app's own vlucas/phpdotenv, run as the app's user.
_sls_env_read() {   # <app> <release dir>
    local app="$1" rel="$2" php
    php=$(app_get "$app" php)
    # shellcheck disable=SC2016
    app_as "$app" "${SLS_PHP_BIN:-/usr/bin/php${php}}" -d display_errors=stderr -d memory_limit=256M -r '
        $dir = $argv[1];
        require $dir . "/vendor/autoload.php";
        if (!class_exists(\Dotenv\Dotenv::class)) { fwrite(STDERR, "vlucas/phpdotenv is not installed\n"); exit(3); }
        $v = is_file($dir . "/.env") ? \Dotenv\Dotenv::createArrayBacked($dir)->load() : [];
        echo json_encode((object) $v, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_INVALID_UTF8_SUBSTITUTE);
    ' "$rel"
}

# ── The server: network, NAT, proxy ──────────────────────────

_sls_instance() {   # → {instance, vpc, subnet, az, ip, eni, sgs, arch, srcdst, public_dns, public_ip}
    local id out
    id=$(_sls_instance_id)
    [[ -n "$id" ]] || id=$(_aws_imds "meta-data/instance-id") || { error "No instance id: run sudo cipi aws install again"; return 1; }
    out=$(_sls_run "Read this instance" ec2 describe-instances --instance-ids "$id") || return 1
    jq -c --arg id "$id" '.Reservations[0].Instances[0] | {
        instance: $id, vpc: .VpcId, subnet: .SubnetId, az: .Placement.AvailabilityZone,
        ip: .PrivateIpAddress,
        eni: ([(.NetworkInterfaces // [])[] | select(.Attachment.DeviceIndex == 0) | .NetworkInterfaceId][0]),
        sgs: [(.SecurityGroups // [])[].GroupId], arch: (.Architecture // "x86_64"),
        srcdst: (.SourceDestCheck // true), public_dns: (.PublicDnsName // ""), public_ip: (.PublicIpAddress // "")}' <<< "$out"
}

# The boundary the account owner created has the statements Lambda needs.
_sls_boundary_ok() {
    local acct arn ver doc missing want
    acct=$(_aws_account); arn=$(_aws_boundary_arn "$acct")
    ver=$(_aws iam get-policy --policy-arn "$arn" 2>/dev/null | jq -r '.Policy.DefaultVersionId // empty')
    if [[ -z "$ver" ]]; then
        error "The policy ${AWS_BOUNDARY} cannot be read — sudo cipi aws policy shows the policies"
        return 1
    fi
    doc=$(_sls_run "Read the policy ${AWS_BOUNDARY}" iam get-policy-version --policy-arn "$arn" --version-id "$ver") || return 1
    want=$(_aws_policy_boundary | jq -c '[.Statement[].Sid | select(startswith("Lambda"))]')
    missing=$(jq -r --argjson want "$want" '
        (.PolicyVersion.Document | if type == "string" then fromjson else . end) as $d
        | $want - [($d.Statement // [])[] | .Sid // empty] | join(", ")' <<< "$doc" 2>/dev/null || echo "?")
    [[ -z "$missing" ]] && return 0
    error "The policy ${AWS_BOUNDARY} has no statements for Lambda yet (${missing}) — sudo cipi aws policy prints it: IAM → Policies → ${AWS_BOUNDARY} → Edit → JSON"
    return 1
}

_sls_sg_find() {   # <vpc> <name> — the group's id, or nothing
    _aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$1" "Name=group-name,Values=$2" 2>/dev/null \
        | jq -r '.SecurityGroups[0].GroupId // empty'
}

_sls_net_ensure() {   # <instance json> <nat>
    local inst="$1" nat="$2" cfg vpc id sg_l sg_i name out vpcs used cidr subnet rt assoc
    cfg=$(_sls_cfg); vpc=$(jq -r .vpc <<< "$inst"); id=$(jq -r .instance <<< "$inst")

    # The functions' security group: nothing comes in, everything goes out.
    sg_l=$(jq -r '.sg_lambda // empty' <<< "$cfg")
    name="cipi-lambda-${id}"
    [[ -n "$sg_l" ]] || sg_l=$(_sls_sg_find "$vpc" "$name")
    if [[ -z "$sg_l" ]]; then
        step "Security group for the functions..."
        out=$(_sls_run "Create the functions' security group" ec2 create-security-group --group-name "$name" \
            --description "Cipi: the Lambda functions of ${id}" --vpc-id "$vpc" \
            --tag-specifications "$(_sls_tagspec security-group "$name")") || return 1
        sg_l=$(jq -r '.GroupId' <<< "$out")
    fi
    _sls_cfg_update '.sg_lambda = $s' --arg s "$sg_l" || return 1

    # On the instance: everything from the functions (the database, Valkey
    # and, with NAT on the instance, what they send out). UFW decides the ports.
    sg_i=$(jq -r '.sg_instance // empty' <<< "$cfg")
    name="cipi-from-lambda-${id}"
    [[ -n "$sg_i" ]] || sg_i=$(_sls_sg_find "$vpc" "$name")
    if [[ -z "$sg_i" ]]; then
        step "Security group of the server for the functions..."
        out=$(_sls_run "Create the server's security group" ec2 create-security-group --group-name "$name" \
            --description "Cipi: from the Lambda functions to ${id}" --vpc-id "$vpc" \
            --tag-specifications "$(_sls_tagspec security-group "$name")") || return 1
        sg_i=$(jq -r '.GroupId' <<< "$out")
    fi
    out=$(_aws ec2 authorize-security-group-ingress --group-id "$sg_i" \
        --ip-permissions "$(jq -nc --arg g "$sg_l" '[{IpProtocol: "-1", UserIdGroupPairs: [{GroupId: $g, Description: "Cipi Lambda functions"}]}]')" 2>&1) \
        || grep -q 'InvalidPermission.Duplicate' <<< "$out" \
        || { error "Open the server to the functions: $(tr '\n' ' ' <<< "$out" | cut -c1-400)"; return 1; }
    _sls_cfg_update '.sg_instance = $s' --arg s "$sg_i" || return 1
    if ! jq -e --arg s "$sg_i" '.sgs | index($s)' <<< "$inst" >/dev/null; then
        step "Attaching ${sg_i} to this instance..."
        # shellcheck disable=SC2046
        _sls_run "Attach the security group" ec2 modify-instance-attribute --instance-id "$id" \
            --groups $(jq -r '.sgs[]' <<< "$inst") "$sg_i" >/dev/null || return 1
    fi

    # A private subnet in the server's availability zone: the database is
    # there, and one zone is what the server itself has.
    subnet=$(jq -r '.subnet // empty' <<< "$cfg")
    if [[ -z "$subnet" ]]; then
        step "Private subnet for the functions..."
        vpcs=$(_sls_run "Read the VPC" ec2 describe-vpcs --vpc-ids "$vpc" \
            | jq -r '[(.Vpcs[0].CidrBlockAssociationSet // [])[] | select(.CidrBlockState.State == "associated") | .CidrBlock] | join(",")') || return 1
        used=$(_sls_run "Read the subnets" ec2 describe-subnets --filters "Name=vpc-id,Values=${vpc}" \
            | jq -r '[.Subnets[].CidrBlock] | join(",")') || return 1
        cidr=$(_sls_py cidr "$vpcs" "$used" 26) || { error "No free /26 left in the VPC (${vpcs}) for the functions"; return 1; }
        out=$(_sls_run "Create the subnet" ec2 create-subnet --vpc-id "$vpc" --cidr-block "$cidr" \
            --availability-zone "$(jq -r .az <<< "$inst")" \
            --tag-specifications "$(_sls_tagspec subnet "cipi-lambda-${id}")") || return 1
        subnet=$(jq -r '.Subnet.SubnetId' <<< "$out")
        _sls_cfg_update '.subnet = $s | .cidr = $c | .vpc_cidrs = ($v | split(","))' --arg s "$subnet" --arg c "$cidr" --arg v "$vpcs" || return 1
    fi
    rt=$(jq -r '.route_table // empty' <<< "$cfg")
    if [[ -z "$rt" ]]; then
        out=$(_sls_run "Create the route table" ec2 create-route-table --vpc-id "$vpc" \
            --tag-specifications "$(_sls_tagspec route-table "cipi-lambda-${id}")") || return 1
        rt=$(jq -r '.RouteTable.RouteTableId' <<< "$out")
        _sls_cfg_update '.route_table = $r' --arg r "$rt" || return 1
    fi
    if [[ -z "$(jq -r '.rt_assoc // empty' <<< "$cfg")" ]]; then
        assoc=$(_sls_run "Associate the route table" ec2 associate-route-table --route-table-id "$rt" --subnet-id "$subnet" \
            | jq -r '.AssociationId') || return 1
        _sls_cfg_update '.rt_assoc = $a' --arg a "$assoc" || return 1
    fi
    _sls_cfg_update '.instance = $i | .vpc = $v | .az = $z | .ip = $ip | .eni = $e | .arch = $a' \
        --arg i "$id" --arg v "$vpc" --arg z "$(jq -r .az <<< "$inst")" --arg ip "$(jq -r .ip <<< "$inst")" \
        --arg e "$(jq -r .eni <<< "$inst")" --arg a "$(jq -r .arch <<< "$inst")" || return 1
    _sls_nat_ensure "$inst" "$nat"
}

# The default route of the functions' subnet.
_sls_route_set() {   # <route table> <--network-interface-id eni|--nat-gateway-id nat> <id>
    local out
    out=$(_aws ec2 create-route --route-table-id "$1" --destination-cidr-block 0.0.0.0/0 "$2" "$3" 2>&1) && return 0
    if grep -q 'RouteAlreadyExists' <<< "$out"; then
        _sls_run "Set the default route" ec2 replace-route --route-table-id "$1" --destination-cidr-block 0.0.0.0/0 "$2" "$3" >/dev/null
        return
    fi
    error "Set the default route: $(tr '\n' ' ' <<< "$out" | cut -c1-400)"
    return 1
}

_sls_nat_block() {   # <cidr> <vpc cidrs, comma separated>
    local c v
    printf '%s\n' "${SLS_NAT_BEGIN} — the Lambda functions' subnet goes out through this server"
    printf '%s\n' "*nat" ":POSTROUTING ACCEPT [0:0]"
    IFS=, read -ra c <<< "$2"
    for v in "${c[@]}"; do [[ -n "$v" ]] && printf -- '-A POSTROUTING -s %s -d %s -j RETURN\n' "$1" "$v"; done
    printf -- '-A POSTROUTING -s %s -j MASQUERADE\n' "$1"
    printf '%s\n' "COMMIT" "$SLS_NAT_END"
}

_sls_nat_strip() {   # <file> — to stdout
    perl -0777 -pe 's{^# BEGIN Cipi Lambda NAT[^\n]*\n.*?^# END Cipi Lambda NAT[^\n]*\n?}{}gms' -- "$1"
}

_sls_nat_host_on() {   # <cidr> <vpc cidrs>
    local f="${AWS_UFW_BEFORE}" tmp
    command -v ufw &>/dev/null || { error "UFW is not installed"; return 1; }
    printf 'net.ipv4.ip_forward=1\n' > "$SLS_SYSCTL"
    sysctl -q -p "$SLS_SYSCTL" >/dev/null 2>&1 || sysctl -q -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
    # From the panel, php-fpm's sandbox keeps the kernel's settings read-only
    # as well (ProtectKernelTunables=): it failed there without a word, and
    # the functions had no way out until the next boot.
    if [[ "$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null)" != "1" ]]; then
        if _cipi_private_mount_ns; then
            _cipi_sandbox_open /proc/sys
            sysctl -q -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
        fi
        if [[ "$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null)" != "1" ]]; then
            warn "IP forwarding could not be turned on now — it is in ${SLS_SYSCTL} and applies at the next boot, or from a shell: sysctl -p ${SLS_SYSCTL}"
        fi
    fi
    tmp=$(mktemp "$(dirname -- "$f")/.cipi-lambda.XXXXXX") || return 1
    { _sls_nat_block "$1" "$2"; _sls_nat_strip "$f"; } > "$tmp" || { rm -f "$tmp"; return 1; }
    if cmp -s "$tmp" "$f"; then rm -f "$tmp"; else
        [[ -f "${f}.cipi-lambda-orig" ]] || cp -p -- "$f" "${f}.cipi-lambda-orig"
        chmod --reference="$f" -- "$tmp" 2>/dev/null || chmod 640 -- "$tmp"
        mv -f -- "$tmp" "$f"
    fi
    ufw route allow from "$1" comment 'cipi-lambda' >/dev/null 2>&1 || { error "ufw route allow from $1 failed"; return 1; }
    ufw reload >/dev/null 2>&1 || { error "ufw reload failed — check: sudo ufw status"; return 1; }
}

_sls_nat_host_off() {   # <cidr>
    local f="${AWS_UFW_BEFORE}" tmp
    if [[ -f "$f" ]] && grep -qF "$SLS_NAT_BEGIN" "$f"; then
        tmp=$(mktemp "$(dirname -- "$f")/.cipi-lambda.XXXXXX") || return 1
        _sls_nat_strip "$f" > "$tmp" && chmod --reference="$f" -- "$tmp" 2>/dev/null; mv -f -- "$tmp" "$f"
    fi
    [[ -n "${1:-}" ]] && { yes | ufw route delete allow from "$1" >/dev/null 2>&1 || true; }
    rm -f "$SLS_SYSCTL"
    command -v ufw &>/dev/null && ufw reload >/dev/null 2>&1 || true
}

_sls_nat_ensure() {   # <instance json> <instance|gateway>
    local inst="$1" nat="$2" cfg rt cur id out alloc ngw vpcs cidr
    cfg=$(_sls_cfg); rt=$(jq -r .route_table <<< "$cfg"); cur=$(jq -r '.nat // empty' <<< "$cfg")
    id=$(jq -r .instance <<< "$inst"); cidr=$(jq -r .cidr <<< "$cfg"); vpcs=$(jq -r '.vpc_cidrs | join(",")' <<< "$cfg")
    case "$nat" in
        instance)
            if [[ -z "$(jq -r .public_ip <<< "$inst")" ]]; then
                error "This instance has no public address: it cannot be the functions' NAT — use --nat=gateway"
                return 1
            fi
            step "NAT on this server for the functions' subnet..."
            if [[ "$(jq -r .srcdst <<< "$inst")" != "false" ]]; then
                _sls_run "Turn off the source/destination check" ec2 modify-instance-attribute --instance-id "$id" --no-source-dest-check >/dev/null || return 1
            fi
            _sls_nat_host_on "$cidr" "$vpcs" || return 1
            _sls_route_set "$rt" --network-interface-id "$(jq -r .eni <<< "$inst")" || return 1
            ;;
        gateway)
            ngw=$(jq -r '.nat_gateway // empty' <<< "$cfg")
            if [[ -z "$ngw" ]]; then
                step "NAT gateway (it has an hourly cost on AWS)..."
                out=$(_sls_run "Allocate an address" ec2 allocate-address --domain vpc \
                    --tag-specifications "$(_sls_tagspec elastic-ip "cipi-lambda-${id}")") || return 1
                alloc=$(jq -r .AllocationId <<< "$out")
                _sls_cfg_update '.eip_alloc = $a' --arg a "$alloc" || return 1
                out=$(_sls_run "Create the NAT gateway" ec2 create-nat-gateway --subnet-id "$(jq -r .subnet <<< "$inst")" \
                    --allocation-id "$alloc" --tag-specifications "$(_sls_tagspec natgateway "cipi-lambda-${id}")") || return 1
                ngw=$(jq -r .NatGateway.NatGatewayId <<< "$out")
                _sls_cfg_update '.nat_gateway = $n' --arg n "$ngw" || return 1
                _sls_run "Wait for the NAT gateway" ec2 wait nat-gateway-available --nat-gateway-ids "$ngw" >/dev/null || return 1
            fi
            _sls_route_set "$rt" --nat-gateway-id "$ngw" || return 1
            ;;
        *) error "--nat is instance or gateway"; return 1 ;;
    esac
    _sls_cfg_update '.nat = $n' --arg n "$nat" || return 1
    # The mode left behind.
    if [[ "$cur" == instance && "$nat" != instance ]]; then
        _sls_nat_host_off "$cidr"
        _aws ec2 modify-instance-attribute --instance-id "$id" --source-dest-check >/dev/null 2>&1 || true
    fi
    if [[ "$cur" == gateway && "$nat" != gateway ]]; then _sls_nat_gateway_remove || true; fi
    return 0
}

_sls_nat_gateway_remove() {
    local cfg ngw alloc
    cfg=$(_sls_cfg); ngw=$(jq -r '.nat_gateway // empty' <<< "$cfg"); alloc=$(jq -r '.eip_alloc // empty' <<< "$cfg")
    if [[ -n "$ngw" ]]; then
        step "Deleting the NAT gateway ${ngw}..."
        _sls_run "Delete the NAT gateway" ec2 delete-nat-gateway --nat-gateway-id "$ngw" >/dev/null || return 1
        _aws ec2 wait nat-gateway-deleted --nat-gateway-ids "$ngw" >/dev/null 2>&1 || true
        _sls_cfg_update 'del(.nat_gateway)' || return 1
    fi
    if [[ -n "$alloc" ]]; then
        _sls_run "Release the address" ec2 release-address --allocation-id "$alloc" >/dev/null || return 1
        _sls_cfg_update 'del(.eip_alloc)' || return 1
    fi
}

# The bucket of the server: the code Lambda is given, and the assets of
# primary mode. Private; the assets reach CloudFront only.
_sls_bucket_ensure() {
    local b region
    b=$(_sls_cfg | jq -r '.bucket // empty')
    [[ -n "$b" ]] && return 0
    b="cipi-lambda-$(openssl rand -hex 6)"; region=$(_aws_region)
    step "Bucket ${b} for the code and the assets..."
    if [[ "$region" == "us-east-1" ]]; then
        _sls_run "Create the bucket" s3api create-bucket --bucket "$b" >/dev/null || return 1
    else
        _sls_run "Create the bucket" s3api create-bucket --bucket "$b" --create-bucket-configuration "LocationConstraint=${region}" >/dev/null || return 1
    fi
    _sls_run "Block public access" s3api put-public-access-block --bucket "$b" \
        --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true >/dev/null || return 1
    _sls_run "Expire old code" s3api put-bucket-lifecycle-configuration --bucket "$b" \
        --lifecycle-configuration '{"Rules":[{"ID":"cipi-artifacts","Filter":{"Prefix":"artifacts/"},"Status":"Enabled","Expiration":{"Days":14}}]}' >/dev/null || return 1
    _sls_run "Tag the bucket" s3api put-bucket-tagging --bucket "$b" \
        --tagging "$(jq -nc --arg i "$(_sls_instance_id)" '{TagSet: [{Key: "cipi:server", Value: $i}]}')" >/dev/null || return 1
    _sls_cfg_update '.bucket = $b' --arg b "$b" || return 1
    _sls_bucket_policy_sync
}

# HTTPS only; the assets of each primary app readable by its distribution.
_sls_bucket_policy_sync() {
    local b dists
    b=$(_sls_cfg | jq -r '.bucket // empty'); [[ -n "$b" ]] || return 0
    dists=$(vault_read apps.json | jq -c '[to_entries[] | select(.value.serverless.primary.distribution_arn // "" != "") | {app: .key, arn: .value.serverless.primary.distribution_arn}]')
    _sls_run "Set the bucket policy" s3api put-bucket-policy --bucket "$b" --policy "$(jq -nc --arg b "$b" --argjson d "$dists" '
        {Version: "2012-10-17", Statement: ([
          {Sid: "HttpsOnly", Effect: "Deny", Principal: "*", Action: "s3:*",
           Resource: [("arn:aws:s3:::" + $b), ("arn:aws:s3:::" + $b + "/*")],
           Condition: {Bool: {"aws:SecureTransport": "false"}}}] +
          [$d[] | {Sid: ("Assets" + (.app | ascii_upcase)), Effect: "Allow", Principal: {Service: "cloudfront.amazonaws.com"},
            Action: "s3:GetObject", Resource: ("arn:aws:s3:::" + $b + "/assets/" + .app + "/*"),
            Condition: {StringEquals: {"AWS:SourceArn": .arn}}}])}')" >/dev/null
}

# The IAM user of the proxy: it may only invoke cipi-* functions.
_sls_invoke_user_ensure() {
    local id user acct region out kid ks cred="${SLS_ETC}/credentials"
    id=$(_sls_instance_id); user=$(_sls_invoke_user "$id"); acct=$(_aws_account); region=$(_aws_region)
    if ! _aws iam get-user --user-name "$user" >/dev/null 2>&1; then
        step "IAM user ${user} (invoke only)..."
        _sls_run "Create the IAM user" iam create-user --user-name "$user" --path "$AWS_IAM_PATH" \
            --permissions-boundary "$(_aws_boundary_arn "$acct")" \
            --tags "Key=cipi:server,Value=${id}" "Key=cipi:host,Value=$(hostname)" >/dev/null || return 1
    fi
    _sls_run "Set the policy of ${user}" iam put-user-policy --user-name "$user" --policy-name cipi-invoke \
        --policy-document "$(jq -nc --arg r "arn:aws:lambda:${region}:${acct}:function:cipi-*" \
            '{Version: "2012-10-17", Statement: [{Sid: "InvokeCipiFunctions", Effect: "Allow", Action: ["lambda:InvokeFunction"], Resource: $r}]}')" >/dev/null || return 1
    kid=$(_sls_cfg | jq -r '.invoke_key_id // empty')
    if [[ -n "$kid" && -s "$cred" ]] && _aws iam list-access-keys --user-name "$user" 2>/dev/null | jq -e --arg k "$kid" '.AccessKeyMetadata | map(.AccessKeyId) | index($k)' >/dev/null; then
        return 0
    fi
    while IFS= read -r k; do
        [[ -n "$k" ]] && _aws iam delete-access-key --user-name "$user" --access-key-id "$k" >/dev/null 2>&1 || true
    done < <(_aws iam list-access-keys --user-name "$user" 2>/dev/null | jq -r '.AccessKeyMetadata[].AccessKeyId')
    out=$(_sls_run "Create the proxy's access key" iam create-access-key --user-name "$user") || return 1
    kid=$(jq -r .AccessKey.AccessKeyId <<< "$out"); ks=$(jq -r .AccessKey.SecretAccessKey <<< "$out")
    _aws_key_id_ok "$kid" && _aws_secret_ok "$ks" || { error "AWS returned an unexpected access key"; return 1; }
    install -d -m 750 -o root -g "$SLS_USER" "$SLS_ETC"
    ( umask 077; jq -n --arg k "$kid" --arg s "$ks" '{access_key_id: $k, secret_access_key: $s}' > "${cred}.tmp" ) || return 1
    chown "${SLS_USER}:${SLS_USER}" "${cred}.tmp" && chmod 400 "${cred}.tmp" && mv -f "${cred}.tmp" "$cred" || return 1
    _sls_cfg_update '.invoke_user = $u | .invoke_key_id = $k' --arg u "$user" --arg k "$kid" || return 1
    info "New access key ${kid} for the proxy — AWS can take up to a minute before it works"
}

_sls_proxy_units() {
    cat > "${SLS_UNITS}/cipi-lambda-proxy.socket" <<EOF
[Unit]
Description=Cipi — the socket nginx sends the Lambda routes of the apps to

[Socket]
ListenStream=${SLS_SOCK}
SocketUser=root
SocketGroup=www-data
SocketMode=0660

[Install]
WantedBy=sockets.target
EOF
    cat > "${SLS_UNITS}/cipi-lambda-proxy.service" <<EOF
[Unit]
Description=Cipi — from nginx to the Lambda functions of the apps (SigV4)
Requires=cipi-lambda-proxy.socket
After=network-online.target cipi-lambda-proxy.socket

[Service]
User=${SLS_USER}
Group=${SLS_USER}
ExecStart=/usr/bin/python3 -I ${SLS_BIN}/proxy.py serve --config ${SLS_ETC}/functions.json --credentials ${SLS_ETC}/credentials
Restart=always
RestartSec=2
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
CapabilityBoundingSet=
LockPersonality=yes

[Install]
WantedBy=multi-user.target
EOF
}

# The proxy's code, its user and its units; restarted when its code changed.
_sls_proxy_install() {
    local changed=false
    id "$SLS_USER" &>/dev/null || useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin --user-group "$SLS_USER" \
        || { error "Could not create the user ${SLS_USER}"; return 1; }
    install -d -m 755 "$SLS_BIN"
    install -d -m 750 -o root -g "$SLS_USER" "$SLS_ETC"
    if ! cmp -s "${CIPI_LIB}/cipi-lambda-proxy.py" "${SLS_BIN}/proxy.py"; then
        install -m 644 "${CIPI_LIB}/cipi-lambda-proxy.py" "${SLS_BIN}/proxy.py"
        changed=true
    fi
    [[ -f "${SLS_ETC}/functions.json" ]] || _sls_proxy_config_sync
    _sls_proxy_units
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl enable --now cipi-lambda-proxy.socket >/dev/null 2>&1 || { error "cipi-lambda-proxy.socket did not start"; return 1; }
    systemctl enable cipi-lambda-proxy.service >/dev/null 2>&1 || true
    if [[ "$changed" == true ]] || ! systemctl is-active --quiet cipi-lambda-proxy.service; then
        systemctl restart cipi-lambda-proxy.service >/dev/null 2>&1 || { error "cipi-lambda-proxy did not start — journalctl -u cipi-lambda-proxy"; return 1; }
    fi
}

# Which app's routes invoke which function: what the proxy reads.
_sls_proxy_config_sync() {
    local tmp
    [[ -d "$SLS_ETC" ]] || return 0
    tmp=$(mktemp "${SLS_ETC}/.functions.XXXXXX") || return 1
    vault_read apps.json | jq --arg r "$(_aws_region)" '{region: $r, apps: (
        to_entries | map(select((.value.serverless.mode // "") == "offload" and (.value.serverless.version // "") != "")
          | {key: .key, value: {function: ("cipi-" + .key + "-web"), qualifier: "live", timeout: (.value.serverless.timeout // 30)}})
        | from_entries)}' > "$tmp" || { rm -f "$tmp"; return 1; }
    chown "root:${SLS_USER}" "$tmp" 2>/dev/null || true
    chmod 640 "$tmp"
    mv -f "$tmp" "${SLS_ETC}/functions.json"
}

# The ports of the server the functions reach (database, Valkey, …): one
# systemd-socket-proxyd on the private address for each, and UFW open to
# them from the functions' subnet only.
_sls_ports_wanted() {
    vault_read apps.json | jq -r '[to_entries[] | (.value.serverless.ports // [])[]] | unique | .[]'
}

_sls_listening_all() {   # <port> — something already listens on every address
    ss -ltnH "sport = :$1" 2>/dev/null | awk '{print $4}' | grep -qE '^(0\.0\.0\.0|\*|\[::\]):'"$1"'$'
}

_sls_forward_unit() {   # <port> <ip>
    local p="$1" ip="$2"
    cat > "${SLS_UNITS}/cipi-lambda-fwd-${p}.socket" <<EOF
[Unit]
Description=Cipi — port ${p} of this server on its private address, for the Lambda functions

[Socket]
ListenStream=${ip}:${p}
FreeBind=yes

[Install]
WantedBy=sockets.target
EOF
    cat > "${SLS_UNITS}/cipi-lambda-fwd-${p}.service" <<EOF
[Unit]
Description=Cipi — ${ip}:${p} to 127.0.0.1:${p}, for the Lambda functions
Requires=cipi-lambda-fwd-${p}.socket
After=cipi-lambda-fwd-${p}.socket

[Service]
ExecStart=${SLS_SOCKET_PROXYD} --connections-max=512 127.0.0.1:${p}
DynamicUser=yes
PrivateTmp=yes
NoNewPrivileges=yes
EOF
}

_sls_host_sync() {
    local cfg ip cidr have want p changed=false
    cfg=$(_sls_cfg); ip=$(jq -r '.ip // empty' <<< "$cfg"); cidr=$(jq -r '.cidr // empty' <<< "$cfg")
    [[ -n "$ip" && -n "$cidr" ]] || return 0
    have=$(jq -r '(.ports // [])[]' <<< "$cfg")
    want=$(_sls_ports_wanted)
    for p in $want; do
        if ! _sls_listening_all "$p"; then
            _sls_forward_unit "$p" "$ip"; changed=true
        fi
        ufw allow proto tcp from "$cidr" to "$ip" port "$p" comment 'cipi-lambda' >/dev/null 2>&1 || warn "ufw allow ${p} from ${cidr} failed"
    done
    for p in $have; do
        grep -qx "$p" <<< "$want" && continue
        systemctl disable --now "cipi-lambda-fwd-${p}.socket" "cipi-lambda-fwd-${p}.service" >/dev/null 2>&1 || true
        rm -f "${SLS_UNITS}/cipi-lambda-fwd-${p}.socket" "${SLS_UNITS}/cipi-lambda-fwd-${p}.service"
        yes | ufw delete allow proto tcp from "$cidr" to "$ip" port "$p" >/dev/null 2>&1 || true
        changed=true
    done
    [[ "$changed" == true ]] && systemctl daemon-reload >/dev/null 2>&1
    for p in $want; do
        [[ -f "${SLS_UNITS}/cipi-lambda-fwd-${p}.socket" ]] || continue
        systemctl enable --now "cipi-lambda-fwd-${p}.socket" >/dev/null 2>&1 || warn "cipi-lambda-fwd-${p}.socket did not start"
    done
    _sls_cfg_update '.ports = ($p | split(" ") | map(select(. != "") | tonumber))' --arg p "$(echo $want)"
}

_sls_setup() {
    local nat inst cfg a
    unset ARG_nat 2>/dev/null || true
    parse_args "$@"
    _aws_need_installed
    cfg=$(_sls_cfg)
    nat="${ARG_nat:-$(jq -r '.nat // "instance"' <<< "$cfg")}"
    [[ "$nat" == instance || "$nat" == gateway ]] || { error "--nat is instance (this server, no extra cost) or gateway (an AWS NAT gateway)"; exit 1; }
    for a in python3 openssl ss; do command -v "$a" &>/dev/null || { error "${a} is not installed"; exit 1; }; done
    [[ -x "$SLS_SOCKET_PROXYD" ]] || { error "${SLS_SOCKET_PROXYD} is missing (systemd)"; exit 1; }
    _aws_guard_effective || { error "The metadata guard is not working — sudo cipi aws install puts it back first"; exit 1; }
    _sls_boundary_ok || exit 1
    inst=$(_sls_instance) || exit 1
    install -d -m 700 "$SLS_VAR" "${SLS_VAR}/build"
    _sls_net_ensure "$inst" "$nat" || exit 1
    # RDS and ElastiCache (lib/aws-data.sh) let the functions in from now on.
    if declare -F _awsd_net_exists >/dev/null 2>&1 && _awsd_net_exists; then
        _awsd_sg_sync || warn "RDS and ElastiCache do not let the functions in yet: run sudo cipi serverless setup again"
    fi
    _sls_bucket_ensure || exit 1
    _sls_proxy_install || exit 1
    _sls_invoke_user_ensure || exit 1
    systemctl restart cipi-lambda-proxy.service >/dev/null 2>&1 || true
    _sls_host_sync
    _sls_cfg_update '.setup_at = (.setup_at // $t)' --arg t "$(_sls_now)" || exit 1
    log_action "SERVERLESS SETUP: subnet=$(_sls_cfg | jq -r .subnet) nat=${nat}"
    success "Lambda ready on this server — subnet $(_sls_cfg | jq -r '.cidr'), NAT: ${nat}"
    echo -e "  ${DIM}Next: sudo cipi serverless enable <app> --mode=offload --routes=/pdf/${NC}"
}

# ── The functions of an app ──────────────────────────────────

_sls_role_policy() {   # <app>
    local app="$1" acct region st md bk qs
    acct=$(_aws_account); region=$(_aws_region)
    st=$(_aws_state "$app"); md=$(_aws_mail_domain "$st"); bk=$(_aws_bucket "$st")
    qs=$(jq -r 'if (.queues.attached // false) then (.queues.names // []) | join(",") else "" end' <<< "$st")
    jq -n --arg acct "$acct" --arg region "$region" --arg a "$app" --argjson extra "$(_aws_policy_app "$acct" "$region" "$md" "$bk" "$app" "$qs" | jq -c '.Statement')" '
      {Version: "2012-10-17", Statement: ([
        {Sid: "Logs", Effect: "Allow", Action: ["logs:CreateLogStream", "logs:PutLogEvents"],
         Resource: ["arn:aws:logs:" + $region + ":" + $acct + ":log-group:/aws/lambda/cipi-" + $a + "-*:*"]},
        {Sid: "Network", Effect: "Allow",
         Action: ["ec2:CreateNetworkInterface", "ec2:DescribeNetworkInterfaces", "ec2:DescribeSubnets", "ec2:DeleteNetworkInterface",
                  "ec2:AssignPrivateIpAddresses", "ec2:UnassignPrivateIpAddresses"], Resource: "*"},
        {Sid: "Secrets", Effect: "Allow", Action: ["ssm:GetParameters", "ssm:GetParameter"],
         Resource: ("arn:aws:ssm:" + $region + ":" + $acct + ":parameter/cipi/" + $a + "/*")},
        {Sid: "SecretsKey", Effect: "Allow", Action: ["kms:Decrypt"], Resource: "*",
         Condition: {StringEquals: {"kms:ViaService": ("ssm." + $region + ".amazonaws.com")}}}
      ] + $extra)}'
}

# The resource is this server's: a function, a role, of the same name on
# another Cipi server of the account is not taken over.
_sls_owned() {   # <tags json> <what>
    local owner
    owner=$(jq -r '.["cipi:server"] // empty' <<< "$1" 2>/dev/null)
    [[ -z "$owner" || "$owner" == "$(_sls_instance_id)" ]] && return 0
    error "${2} belongs to another Cipi server of this AWS account (${owner}) — an app name is one per account for Lambda"
    return 1
}

_sls_role_ensure() {   # <app> → the role's ARN
    local app="$1" role out acct
    role=$(_sls_role "$app"); acct=$(_aws_account)
    if out=$(_aws iam get-role --role-name "$role" 2>/dev/null); then
        _sls_owned "$(jq -c '[(.Role.Tags // [])[] | {(.Key): .Value}] | add // {}' <<< "$out")" "The role ${role}" || return 1
    else
        out=$(_sls_run "Create the role ${role}" iam create-role --role-name "$role" --path "$AWS_IAM_PATH" \
            --assume-role-policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}' \
            --permissions-boundary "$(_aws_boundary_arn "$acct")" \
            --tags "Key=cipi:server,Value=$(_sls_instance_id)" "Key=cipi:app,Value=${app}") || return 1
    fi
    _sls_run "Set the policy of ${role}" iam put-role-policy --role-name "$role" --policy-name cipi-lambda \
        --policy-document "$(_sls_role_policy "$app")" >/dev/null || return 1
    jq -r '.Role.Arn' <<< "$out"
}

_sls_groups_ensure() {   # <app>
    local g out
    for g in "$(_sls_group "$1" web)" "$(_sls_group "$1" artisan)"; do
        out=$(_aws logs create-log-group --log-group-name "$g" --tags "$(_sls_tags_json "$1")" 2>&1) \
            || grep -q 'ResourceAlreadyExists' <<< "$out" \
            || { error "Create the log group ${g}: $(tr '\n' ' ' <<< "$out" | cut -c1-300)"; return 1; }
        _aws logs put-retention-policy --log-group-name "$g" --retention-in-days 14 >/dev/null 2>&1 || true
    done
}

# .env → SSM, and the function's environment. Sets SLS_ENV_FILE (the
# environment, for --environment file://) and SLS_ENV_VALS (what the .env
# holds: not to be printed).
SLS_ENV_FILE=""; SLS_ENV_VALS=""
_sls_env_sync_inner() {   # <app> <release dir> <runtime class> <release name>
    local app="$1" rel="$2" runtime="$3" relname="$4" vals cfg ip spec plan dir f n st prev
    cfg=$(_sls_cfg); ip=$(jq -r '.ip' <<< "$cfg")
    vals=$(_sls_env_read "$app" "$rel") || { error "The .env of '${app}' could not be read with the app's own phpdotenv"; return 1; }
    jq -e 'type == "object"' <<< "$vals" >/dev/null 2>&1 || { error "The .env of '${app}' did not read as an object"; return 1; }
    SLS_ENV_VALS="$vals"
    st=$(_sls_state "$app"); prev=$(jq -c '.env_hash // {}' <<< "$st")
    # The RDS certificate authorities travel in the package (_sls_package_ca):
    # on Lambda the app reads them there.
    spec=$(jq -n --argjson v "$vals" --arg p "$(_sls_ssm_prefix "$app")" --argjson prev "$prev" --arg ip "$ip" \
        --arg rt "$runtime" --arg rel "$relname" --arg ca "${AWSD_CA_FILE:-/usr/local/share/cipi/rds-ca.pem}" --arg pca "$SLS_PACKAGE_CA" \
        '{values: $v, prefix: $p, previous: $prev, private_ip: $ip,
          fixed: ({LOG_CHANNEL: "stderr", BREF_RUNTIME: $rt, BREF_BINARY_RESPONSES: "1", CIPI_RELEASE: $rel}
                  + (if ($v.MYSQL_ATTR_SSL_CA // "") == $ca then {MYSQL_ATTR_SSL_CA: ("/var/task/" + $pca)} else {} end))}')
    dir=$(mktemp -d "${SLS_VAR}/env.XXXXXX") || return 1
    plan=$(_sls_py env-plan "$dir" <<< "$spec") || { rm -rf "$dir"; error "The environment of '${app}' could not be planned"; return 1; }
    if [[ "$(jq -r .fits <<< "$plan")" != true ]]; then
        rm -rf "$dir"
        error "The function's environment would be $(jq -r .bytes <<< "$plan") bytes; Lambda takes $(jq -r .limit <<< "$plan") — the largest: $(jq -r '.biggest | join(", ")' <<< "$plan"). Remove the keys the app does not use from its .env."
        return 1
    fi
    n=0
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        AWS_MAX_ATTEMPTS=8 _sls_run "Write $(jq -r .Name "$f")" ssm put-parameter --cli-input-json "file://${f}" >/dev/null || { rm -rf "$dir"; return 1; }
        n=$((n + 1))
    done < <(jq -r '.put[]' <<< "$plan")
    rm -rf "$dir"
    local del
    del=$(jq -r '.delete[]' <<< "$plan")
    if [[ -n "$del" ]]; then
        # Ten at a time, what SSM takes.
        # shellcheck disable=SC2046
        while IFS= read -r chunk; do
            [[ -n "$chunk" ]] && _aws ssm delete-parameters --names $chunk >/dev/null 2>&1 || true
        done < <(xargs -n 10 <<< "$del")
    fi
    jq -r '.skipped[] | "  skipped \(.key): \(.why)"' <<< "$plan" | while IFS= read -r l; do info "$l"; done
    _sls_state_update "$app" '.env_hash = $h | .ports = $p | .env_synced_at = $t | .env_counts = {ssm: $s, inline: $i} | .env_revision = $r' \
        --argjson h "$(jq -c .hashes <<< "$plan")" --argjson p "$(jq -c .ports <<< "$plan")" --arg t "$(_sls_now)" \
        --argjson s "$(jq .ssm <<< "$plan")" --argjson i "$(jq .inline <<< "$plan")" --arg r "$(jq -r .variables.CIPI_ENV_REVISION <<< "$plan")" || return 1
    SLS_ENV_FILE="${SLS_VAR}/env-${app}.json"
    ( umask 077; jq '{Variables: .variables}' <<< "$plan" > "$SLS_ENV_FILE" ) || return 1
    (( n > 0 )) && info "SSM: ${n} parameter(s) written under $(_sls_ssm_prefix "$app")"
    return 0
}

_sls_wait_updated() {   # <function>
    _sls_run "Wait for $1" lambda wait function-updated-v2 --function-name "$1" >/dev/null
}

# Create the function, or give it this code and this configuration.
_sls_fn_apply() {   # <app> <function> <handler> <role arn> <layer> <arch> <memory> <timeout> <s3 key> <env file>
    local app="$1" fn="$2" handler="$3" role="$4" layer="$5" arch="$6" mem="$7" to="$8" key="$9" env="${10}"
    local cfg bucket vpc out i
    cfg=$(_sls_cfg); bucket=$(jq -r .bucket <<< "$cfg")
    vpc=$(jq -nc --arg s "$(jq -r .subnet <<< "$cfg")" --arg g "$(jq -r .sg_lambda <<< "$cfg")" '{SubnetIds: [$s], SecurityGroupIds: [$g]}')
    if out=$(_aws lambda get-function --function-name "$fn" 2>/dev/null); then
        _sls_owned "$(jq -c '.Tags // {}' <<< "$out")" "The function ${fn}" || return 1
        _sls_wait_updated "$fn" || return 1
        _sls_run "Upload the code of ${fn}" lambda update-function-code --function-name "$fn" \
            --s3-bucket "$bucket" --s3-key "$key" --architectures "$arch" >/dev/null || return 1
        _sls_wait_updated "$fn" || return 1
        _sls_run "Configure ${fn}" lambda update-function-configuration --function-name "$fn" \
            --role "$role" --handler "$handler" --runtime provided.al2023 --layers "$layer" \
            --memory-size "$mem" --timeout "$to" --environment "file://${env}" --vpc-config "$vpc" >/dev/null || return 1
    else
        # A new role is not usable by Lambda for a few seconds.
        for i in 1 2 3 4 5 6 7 8; do
            out=$(_aws lambda create-function --function-name "$fn" --runtime provided.al2023 --role "$role" \
                --handler "$handler" --code "$(jq -nc --arg b "$bucket" --arg k "$key" '{S3Bucket: $b, S3Key: $k}')" \
                --layers "$layer" --architectures "$arch" --memory-size "$mem" --timeout "$to" \
                --environment "file://${env}" --vpc-config "$vpc" --tags "$(_sls_tags_json "$app")" \
                --description "Cipi: ${app} on $(hostname)" 2>&1) && break
            if grep -qiE 'cannot be assumed|role defined for the function' <<< "$out" && (( i < 8 )); then sleep 5; continue; fi
            error "Create ${fn}: $(tr '\n' ' ' <<< "$out" | cut -c1-500)"
            return 1
        done
        step "Waiting for ${fn} (the first time, Lambda creates its network interface: a minute or two)..."
        _sls_run "Wait for ${fn}" lambda wait function-active-v2 --function-name "$fn" >/dev/null || return 1
    fi
    _sls_wait_updated "$fn"
}

# The function answers on the app's healthcheck, or on / with anything but a 5xx.
_sls_health() {   # <app> <function> <qualifier>
    local app="$1" fn="$2" q="$3" url expect host path query ev out code rc=0
    url=$(app_get "$app" health_url); expect=$(app_get "$app" health_expect)
    host=$(app_get "$app" domain); path="/"; query=""
    if [[ -n "$url" ]]; then
        local rest="${url#*://}"
        host="${rest%%/*}"; host="${host%%:*}"
        path="/${rest#*/}"; [[ "$rest" == */* ]] || path="/"
        [[ "$path" == *\?* ]] && { query="${path#*\?}"; path="${path%%\?*}"; }
    else
        expect="lt500"
    fi
    [[ -n "$expect" ]] || expect=200
    [[ "$host" == \*.* ]] && host="www.${host#\*.}"
    ev=$(mktemp "${SLS_VAR}/ev.XXXXXX") || return 1; out="${ev}.out"
    _sls_proxy_py event --method GET --path "$path" --host "$host" ${query:+--query "$query"} > "$ev" || { rm -f "$ev"; return 1; }
    if ! _sls_run "Invoke ${fn}:${q}" lambda invoke --function-name "$fn" --qualifier "$q" \
            --payload "fileb://${ev}" --cli-read-timeout 0 "$out" > "${ev}.meta"; then
        rm -f "$ev" "$out" "${ev}.meta"; SLS_HEALTH_LINE="the invocation failed"; return 1
    fi
    if [[ -n "$(jq -r '.FunctionError // empty' "${ev}.meta" 2>/dev/null)" ]]; then
        SLS_HEALTH_LINE="the function failed: $(head -c 400 "$out" 2>/dev/null | tr '\n' ' ')"
        rm -f "$ev" "$out" "${ev}.meta"; return 1
    fi
    code=$(_sls_proxy_py check "$out" --expect "$expect") || rc=$?
    rm -f "$ev" "$out" "${ev}.meta"
    SLS_HEALTH_LINE="GET ${path} → ${code:-?}$([[ "$expect" == lt500 ]] && echo " (any status below 500)" || echo " (expected ${expect})")"
    return "$rc"
}
SLS_HEALTH_LINE=""

_sls_alias_to() {   # <function> <version>
    local out
    if out=$(_aws lambda get-alias --function-name "$1" --name live 2>/dev/null); then
        [[ "$(jq -r .FunctionVersion <<< "$out")" == "$2" ]] && return 0
        _sls_run "Move the alias of $1" lambda update-alias --function-name "$1" --name live --function-version "$2" >/dev/null
    else
        _sls_run "Create the alias of $1" lambda create-alias --function-name "$1" --name live --function-version "$2" >/dev/null
    fi
}

_sls_alias_version() { _aws lambda get-alias --function-name "$1" --name live 2>/dev/null | jq -r '.FunctionVersion // empty'; }

# Versions no release on disk needs any more.
_sls_versions_prune() {   # <app> <function>
    local app="$1" fn="$2" keep v
    keep=$(_sls_state "$app" | jq -r '[(.versions // {})[]] + [.version // empty] | unique | .[]')
    while IFS= read -r v; do
        [[ "$v" =~ ^[0-9]+$ ]] || continue
        grep -qx "$v" <<< "$keep" && continue
        _aws lambda delete-function --function-name "$fn" --qualifier "$v" >/dev/null 2>&1 || true
    done < <(_aws lambda list-versions-by-function --function-name "$fn" 2>/dev/null | jq -r '.Versions[].Version')
}

_sls_concurrency() {   # <function> <n>
    local out
    out=$(_aws lambda put-function-concurrency --function-name "$1" --reserved-concurrent-executions "$2" 2>&1) && return 0
    if grep -qi 'UnreservedConcurrentExecution' <<< "$out"; then
        warn "The account's Lambda concurrency is too low to reserve ${2} for $1: it runs without a cap — ask AWS for a higher quota (Service Quotas → Lambda → Concurrent executions)"
        _aws lambda delete-function-concurrency --function-name "$1" >/dev/null 2>&1 || true
        return 2
    fi
    error "Set the concurrency of $1: $(tr '\n' ' ' <<< "$out" | cut -c1-300)"
    return 1
}

# The assets of primary mode, from the release to S3: new files only, none deleted
# (pages still cached may name the old ones).
_sls_assets_sync() {   # <app> <release dir>
    local app="$1" rel="$2" st b a p
    st=$(_sls_state "$app"); b=$(_sls_cfg | jq -r .bucket)
    while IFS= read -r a; do
        [[ -n "$a" ]] || continue
        p="${rel}/public/${a}"
        if [[ -d "$p" ]]; then
            local cc=()
            [[ "$a" == build ]] && cc=(--cache-control "public, max-age=31536000, immutable")
            _sls_run "Copy public/${a}" s3 sync "$p" "s3://${b}/assets/${app}/${a}" --only-show-errors --no-follow-symlinks "${cc[@]}" >/dev/null || return 1
        elif [[ -f "$p" ]]; then
            _sls_run "Copy public/${a}" s3 cp "$p" "s3://${b}/assets/${app}/${a}" --only-show-errors >/dev/null || return 1
        fi
    done < <(jq -r '(.primary.assets_resolved // [])[] | .path' <<< "$st")
}

SLS_DEPLOY_LINE=""
# The live release to Lambda: published, checked, then the alias moved.
# With a version already published for this release, the alias only.
_sls_deploy_locked() {   # <app> <force>
    local app="$1" force="$2" st rel relname fn ver cur arch php layer role key zip pack exts t0 rc=0
    t0=$SECONDS
    st=$(_sls_state "$app")
    rel=$(_sls_release_dir "$app") || { error "'${app}' has no release yet — deploy it first: sudo cipi deploy ${app}"; return 1; }
    relname=$(basename "$rel"); fn=$(_sls_fn "$app" web)
    ver=$(jq -r --arg r "$relname" '.versions[$r] // empty' <<< "$st")
    if [[ "$force" != true && -n "$ver" ]]; then
        cur=$(_sls_alias_version "$fn")
        if [[ "$cur" == "$ver" ]]; then
            SLS_DEPLOY_LINE="release ${relname} already live (version ${ver})"
            info "Lambda: ${SLS_DEPLOY_LINE}"
            return 0
        fi
        step "Lambda: release ${relname} has version ${ver} — moving the alias"
        _sls_alias_to "$fn" "$ver" || return 1
        _sls_state_update "$app" '.version = $v | .release = $r | .deployed_at = $t' --arg v "$ver" --arg r "$relname" --arg t "$(_sls_now)" || return 1
        _sls_proxy_config_sync
        SLS_DEPLOY_LINE="version ${ver} (release ${relname}) live again"
        success "Lambda: ${SLS_DEPLOY_LINE}"
        log_action "SERVERLESS ALIAS: ${app} release=${relname} version=${ver}"
        return 0
    fi

    local problems; problems=$(_sls_code_problems "$app" "$rel")
    if [[ -n "$problems" ]]; then
        while IFS= read -r l; do error "$l"; done <<< "$problems"
        return 1
    fi
    php=$(app_get "$app" php); arch=$(_sls_cfg | jq -r '.arch // "x86_64"')
    layer=$(_sls_layer "$rel" "$php" "$arch") || { error "Bref has no layer for PHP ${php} (${arch}) in $(_aws_region) — vendor/bref/bref/layers.json"; return 1; }

    step "Lambda: environment (.env → SSM)..."
    _sls_env_sync_inner "$app" "$rel" 'Bref\FpmRuntime\Main' "$relname" || return 1
    role=$(_sls_role_ensure "$app") || return 1
    _sls_groups_ensure "$app" || return 1

    step "Lambda: packaging release ${relname}..."
    local ev="${SLS_ENV_VALS:-}"; [[ -n "$ev" ]] || ev='{}'
    exts=$(_sls_extensions "$rel" "$ev")
    zip="${SLS_VAR}/build/${app}-${relname}.zip"
    local -a ca=()
    if [[ "$(jq -r '.MYSQL_ATTR_SSL_CA // ""' <<< "$ev")" == "${AWSD_CA_FILE:-/usr/local/share/cipi/rds-ca.pem}" && -s "${AWSD_CA_FILE:-/usr/local/share/cipi/rds-ca.pem}" ]]; then
        ca=(--ca "${AWSD_CA_FILE:-/usr/local/share/cipi/rds-ca.pem}" "$SLS_PACKAGE_CA")
    fi
    pack=$(_sls_py package "$rel" "$zip" ${exts:+--ext "$exts"} "${ca[@]}") || { rm -f "$zip" "${zip}.part"; error "Packaging failed"; return 1; }
    if (( $(jq -r .bytes <<< "$pack") > 220000000 )); then
        rm -f "$zip"
        error "The release is $(( $(jq -r .bytes <<< "$pack") / 1000000 )) MB unzipped; with Bref's layer Lambda takes 250 MB — trim the AWS SDK (Aws\\Script\\Composer\\Composer::removeUnusedServices) and the dev dependencies"
        return 1
    fi
    info "  $(jq -r .files <<< "$pack") files, $(( $(jq -r .bytes <<< "$pack") / 1000000 )) MB ($(( $(jq -r .zip_bytes <<< "$pack") / 1000000 )) MB zipped)${exts:+, extensions: ${exts}}"
    (( $(jq -r .symlinks_count <<< "$pack") > 0 )) && info "  symlinks left out: $(jq -r '.symlinks_skipped | join(", ")' <<< "$pack")"
    key="artifacts/${app}/${relname}-$(date +%s).zip"
    _sls_run "Upload the package" s3 cp "$zip" "s3://$(_sls_cfg | jq -r .bucket)/${key}" --only-show-errors >/dev/null || { rm -f "$zip"; return 1; }
    rm -f "$zip"

    step "Lambda: updating ${fn}..."
    _sls_fn_apply "$app" "$fn" public/index.php "$role" "$layer" "$arch" \
        "$(jq -r '.memory // 1024' <<< "$st")" "$(jq -r '.timeout // 30' <<< "$st")" "$key" "$SLS_ENV_FILE" || { rm -f "$SLS_ENV_FILE"; return 1; }
    rm -f "$SLS_ENV_FILE"

    step "Lambda: checking the new code before it goes live..."
    if ! _sls_health "$app" "$fn" '$LATEST'; then
        cur=$(_sls_alias_version "$fn")
        error "The new code does not answer on Lambda: ${SLS_HEALTH_LINE} — $([[ -n "$cur" ]] && echo "the routes keep version ${cur}" || echo "nothing is live on Lambda yet")"
        echo -e "  ${DIM}sudo cipi serverless logs ${app} --since=10m${NC}"
        SLS_DEPLOY_LINE="FAILED — ${SLS_HEALTH_LINE}"
        return 1
    fi
    success "  ${SLS_HEALTH_LINE}"
    local rev
    rev=$(_sls_run "Read ${fn}" lambda get-function-configuration --function-name "$fn" | jq -r .RevisionId) || return 1
    ver=$(_sls_run "Publish ${fn}" lambda publish-version --function-name "$fn" --revision-id "$rev" \
        --description "release ${relname}" | jq -r .Version) || return 1
    [[ "$ver" =~ ^[0-9]+$ ]] || { error "Lambda returned no version"; return 1; }

    # Primary: the assets the new pages name are on S3 before they are served.
    if [[ "$(jq -r .mode <<< "$st")" == primary ]]; then
        _sls_primary_assets_resolve "$app" "$rel" || return 1
        _sls_assets_sync "$app" "$rel" || return 1
    fi
    _sls_alias_to "$fn" "$ver" || return 1
    # One environment ready for the first request after the switch.
    _aws lambda invoke --function-name "$fn" --qualifier live --payload "fileb://$(_sls_warm_event "$app")" \
        --cli-read-timeout 0 /dev/null >/dev/null 2>&1 || true
    rm -f "${SLS_VAR}/warm-${app}.json"
    local conc_rc=0
    _sls_concurrency "$fn" "$(jq -r '.concurrency // 10' <<< "$st")" || conc_rc=$?
    (( conc_rc == 1 )) && rc=1

    _sls_state_update "$app" '.version = $v | .release = $r | .deployed_at = $t | .layer = $l | .arch = $a | .php = $p
        | .versions = ((.versions // {}) + {($r): $v} | to_entries | sort_by(.value | tonumber) | .[-($k):] | from_entries)
        | .concurrency_reserved = $c' \
        --arg v "$ver" --arg r "$relname" --arg t "$(_sls_now)" --arg l "$layer" --arg a "$arch" --arg p "$php" \
        --argjson k "$SLS_KEEP_VERSIONS" --argjson c "$([[ $conc_rc -eq 0 ]] && echo true || echo false)" || return 1
    _sls_versions_prune "$app" "$fn"
    _sls_proxy_config_sync
    _sls_host_sync
    if [[ "$(jq -r .mode <<< "$st")" == primary ]]; then
        _sls_primary_ensure "$app" quiet || true
        local dist; dist=$(_sls_state "$app" | jq -r '.primary.distribution_id // empty')
        [[ -n "$dist" ]] && { _sls_global cloudfront create-invalidation --distribution-id "$dist" --paths "/*" >/dev/null 2>&1 || true; }
    fi
    SLS_DEPLOY_LINE="version ${ver} live (release ${relname}, $((SECONDS - t0))s)"
    success "Lambda: ${SLS_DEPLOY_LINE}"
    log_action "SERVERLESS DEPLOY: ${app} release=${relname} version=${ver}"
    return "$rc"
}

_sls_warm_event() {   # <app> → a file with GET / on the app's domain
    local f="${SLS_VAR}/warm-${1}.json"
    _sls_proxy_py event --method GET --path / --host "$(app_get "$1" domain | sed 's/^\*\./www./')" > "$f" 2>/dev/null
    printf '%s' "$f"
}

# With the app's lock: a push deploy and a deploy by hand do not cross.
_sls_deploy() {   # <app> [--force] [--auto]
    local app="$1"; shift
    local force=false auto=false a rc=0
    for a in "$@"; do case "$a" in --force) force=true ;; --auto) auto=true ;; esac; done
    install -d -m 700 "$SLS_VAR" "${SLS_VAR}/build"
    exec {SLS_LOCK_FD}>"${SLS_VAR}/${app}.lock"
    if ! flock -w 900 "$SLS_LOCK_FD"; then
        error "Another Lambda deploy of '${app}' is still running"; return 1
    fi
    _sls_deploy_locked "$app" "$force" || rc=$?
    flock -u "$SLS_LOCK_FD" 2>/dev/null || true
    exec {SLS_LOCK_FD}>&-
    if (( rc != 0 )); then
        local cur; cur=$(_sls_alias_version "$(_sls_fn "$app" web)")
        log_action "SERVERLESS DEPLOY FAIL: ${app} release=$(basename "$(_sls_release_dir "$app" 2>/dev/null || echo ?)")"
        cipi_notify \
            "Cipi Lambda deploy FAILED: ${app} on $(hostname)" \
            "The release live on EC2 could not be put on Lambda.\n\nServer: $(hostname)\nApp: ${app}\nRelease on EC2: $(basename "$(_sls_release_dir "$app" 2>/dev/null || echo ?)")\nOn Lambda: $([[ -n "$cur" ]] && echo "version ${cur} (unchanged)" || echo "nothing live yet")\n${SLS_DEPLOY_LINE:+Result: ${SLS_DEPLOY_LINE}\n}Time: $(notify_now)\n\nLogs: sudo cipi serverless logs ${app} --since=30m\nTry again: sudo cipi serverless deploy ${app}" \
            serverless_deploy_fail
    fi
    [[ "$auto" == true ]] && echo "cipi-serverless-result: $([[ $rc -eq 0 ]] && echo ok || echo failed) ${SLS_DEPLOY_LINE}"
    return "$rc"
}

# Called by lib/deploy.sh after a deploy or a rollback: what is live on EC2,
# on Lambda too. Nothing for an app without Lambda. One line on stdout.
serverless_after_deploy() {   # <app>
    local app="$1" rc=0
    _sls_enabled "$app" || return 0
    _aws_installed && _sls_ready || { echo "not set up on this server"; return 1; }
    ( _sls_deploy "$app" ) >&2 || rc=$?
    local st; st=$(_sls_state "$app")
    if (( rc == 0 )); then
        echo "version $(jq -r '.version // "?"' <<< "$st") (release $(jq -r '.release // "?"' <<< "$st"))"
    else
        echo "FAILED — still version $(jq -r '.version // "none"' <<< "$st") (release $(jq -r '.release // "?"' <<< "$st")); see the deploy log"
    fi
    return "$rc"
}

# ── nginx (called by _create_nginx_vhost in lib/app.sh) ──────

# One location per Lambda route of an app in offload mode, once a version
# is live: to the proxy's socket, the app named in a header nginx sets.
serverless_nginx_blocks() {   # <app> <basic auth block>
    local app="$1" auth="${2:-}" rows r t
    rows=$(vault_read apps.json | jq -r --arg a "$app" '
        .[$a].serverless // {} | select(.mode == "offload" and (.version // "") != "")
        | (.timeout // 30) as $t | (.routes // [])[] | [., ($t | tostring)] | @tsv' 2>/dev/null) || return 0
    [[ -n "$rows" ]] || return 0
    while IFS=$'\t' read -r r t; do
        [[ -n "$r" ]] || continue
        printf '    location ^~ %s {\n' "$r"
        printf '%s' "$auth"
        printf '        client_max_body_size 4m;\n'
        printf '        proxy_http_version 1.1;\n'
        printf '        proxy_set_header Host $host;\n'
        printf '        proxy_set_header X-Real-IP $remote_addr;\n'
        printf '        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;\n'
        printf '        proxy_set_header X-Forwarded-Proto $scheme;\n'
        printf '        proxy_set_header X-Forwarded-Port $server_port;\n'
        printf '        proxy_set_header X-Cipi-Lambda %s;\n' "$app"
        printf '        proxy_set_header Connection "";\n'
        printf '        proxy_connect_timeout 5s;\n'
        printf '        proxy_read_timeout %ss;\n' "$((t + 15))"
        printf '        proxy_send_timeout %ss;\n' "$((t + 15))"
        printf '        proxy_pass http://unix:%s:;\n' "$SLS_SOCK"
        printf '    }\n'
    done <<< "$rows"
}

_sls_vhost_apply() {   # <app> <apps.json entry before>
    declare -f _routes_apply >/dev/null 2>&1 || source "${CIPI_LIB}/routes.sh"
    declare -f _create_nginx_vhost >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
    _routes_apply "$1" "$2"
}

# ── Primary mode: API Gateway, CloudFront, ACM ───────────────

# The assets CloudFront serves from S3: what cipi.yml or --assets lists, or
# what is at the top of public/ but the PHP front controller and storage.
_sls_primary_assets_resolve() {   # <app> <release dir>
    local app="$1" rel="$2" st want list=() e
    st=$(_sls_state "$app"); want=$(jq -r '(.primary.assets // [])[]' <<< "$st")
    if [[ -z "$want" ]]; then
        while IFS= read -r e; do
            case "$e" in index.php|.htaccess|web.config|storage|hot|*.php|.*) continue ;; esac
            [[ -L "${rel}/public/${e}" ]] && continue
            want+="${e}"$'\n'
        done < <(ls -1A "${rel}/public" 2>/dev/null)
    fi
    while IFS= read -r e; do
        [[ -n "$e" && -e "${rel}/public/${e}" && ! -L "${rel}/public/${e}" ]] || continue
        if [[ -d "${rel}/public/${e}" ]]; then list+=("$(jq -nc --arg p "$e" '{path: $p, dir: true}')")
        else list+=("$(jq -nc --arg p "$e" '{path: $p, dir: false}')"); fi
    done <<< "$want"
    if (( ${#list[@]} > 20 )); then
        error "public/ has ${#list[@]} entries to serve from S3; CloudFront takes 20 here — list the ones to serve: --assets=build,favicon.ico,…"
        return 1
    fi
    _sls_state_update "$app" '.primary.assets_resolved = $l' --argjson l "$(printf '%s\n' "${list[@]}" | jq -sc '.')"
}

_sls_primary_domains() {   # <app> → JSON list: the app's domain and aliases
    vault_read apps.json | jq -c --arg a "$1" '[.[$a].domain] + (.[$a].aliases // []) | map(select(. != null and . != "")) | unique'
}

_sls_cert_json() {   # <arn>
    _sls_global acm describe-certificate --certificate-arn "$1" 2>/dev/null | jq -c '.Certificate | {status: .Status,
        records: [(.DomainValidationOptions // [])[] | select(.ResourceRecord != null) | .ResourceRecord | {name: .Name, type: .Type, value: .Value}] | unique}'
}

_sls_primary_ensure() {   # <app> [quiet]
    local app="$1" quiet="${2:-}" st p cfg inst acct region fn arn out api integ cert cj cfarn etag oac dist origin domains spec tmp b
    st=$(_sls_state "$app"); p=$(jq -c '.primary // {}' <<< "$st"); cfg=$(_sls_cfg)
    acct=$(_aws_account); region=$(_aws_region); fn=$(_sls_fn "$app" web)
    arn="arn:aws:lambda:${region}:${acct}:function:${fn}:live"
    [[ -n "$(jq -r '.version // empty' <<< "$st")" ]] || { error "Nothing is live on Lambda for '${app}' yet"; return 1; }

    domains=$(jq -c '.domains // empty' <<< "$p"); [[ -n "$domains" ]] || domains=$(_sls_primary_domains "$app")
    origin=$(jq -r '.origin // empty' <<< "$p")
    if [[ -z "$origin" ]]; then
        inst=$(_sls_instance) || return 1
        origin=$(jq -r .public_dns <<< "$inst")
        [[ -n "$origin" ]] || { error "This instance has no public DNS name: pass --origin=<a hostname of this server>"; return 1; }
    fi
    _sls_state_update "$app" '.primary.domains = $d | .primary.origin = $o' --argjson d "$domains" --arg o "$origin" || return 1

    # API Gateway (HTTP API) → the alias.
    api=$(jq -r '.api_id // empty' <<< "$p")
    if [[ -z "$api" ]]; then
        step "API Gateway for ${app}..."
        out=$(_sls_run "Create the API" apigatewayv2 create-api --name "cipi-${app}" --protocol-type HTTP \
            --tags "$(_sls_tags_json "$app")") || return 1
        api=$(jq -r .ApiId <<< "$out")
        _sls_state_update "$app" '.primary.api_id = $a | .primary.api_endpoint = $e' --arg a "$api" --arg e "$(jq -r .ApiEndpoint <<< "$out")" || return 1
        integ=$(_sls_run "Create the integration" apigatewayv2 create-integration --api-id "$api" --integration-type AWS_PROXY \
            --integration-uri "$arn" --payload-format-version 2.0 --timeout-in-millis 30000 | jq -r .IntegrationId) || return 1
        _sls_run "Create the route" apigatewayv2 create-route --api-id "$api" --route-key '$default' --target "integrations/${integ}" >/dev/null || return 1
        _sls_run "Create the stage" apigatewayv2 create-stage --api-id "$api" --stage-name '$default' --auto-deploy >/dev/null || return 1
        out=$(_aws lambda add-permission --function-name "$fn" --qualifier live --statement-id cipi-apigateway \
            --action lambda:InvokeFunction --principal apigateway.amazonaws.com \
            --source-arn "arn:aws:execute-api:${region}:${acct}:${api}/*" 2>&1) \
            || grep -q 'ResourceConflictException' <<< "$out" \
            || { error "Let API Gateway invoke ${fn}: $(tr '\n' ' ' <<< "$out" | cut -c1-300)"; return 1; }
    fi

    # The certificate, in us-east-1 for CloudFront, validated by DNS.
    cert=$(jq -r '.cert_arn // empty' <<< "$p")
    if [[ -z "$cert" ]]; then
        step "Certificate for $(jq -r 'join(", ")' <<< "$domains") (ACM, us-east-1)..."
        local req=(acm request-certificate --domain-name "$(jq -r '.[0]' <<< "$domains")" --validation-method DNS
            --idempotency-token "cipi$(printf '%s' "${app}$(_sls_instance_id)${domains}" | sha256sum | cut -c1-20)"
            --tags "Key=cipi:server,Value=$(_sls_instance_id)" "Key=cipi:app,Value=${app}") sans=()
        mapfile -t sans < <(jq -r '.[1:][]' <<< "$domains")
        (( ${#sans[@]} > 0 )) && req+=(--subject-alternative-names "${sans[@]}")
        out=$(_sls_global_run "Request the certificate" "${req[@]}") || return 1
        cert=$(jq -r .CertificateArn <<< "$out")
        _sls_state_update "$app" '.primary.cert_arn = $c' --arg c "$cert" || return 1
        sleep 3
    fi
    cj=$(_sls_cert_json "$cert"); [[ -n "$cj" ]] || cj='{"status":"UNKNOWN","records":[]}'
    _sls_state_update "$app" '.primary.cert_status = $s | .primary.cert_records = $r' \
        --arg s "$(jq -r .status <<< "$cj")" --argjson r "$(jq -c .records <<< "$cj")" || return 1

    # The function at the edge that tells the app its host.
    cfarn=$(jq -r '.cf_function_arn // empty' <<< "$p")
    if [[ -z "$cfarn" ]]; then
        tmp=$(mktemp "${SLS_VAR}/cf.XXXXXX") || return 1
        cat > "$tmp" <<'JS'
function handler(event) {
    var request = event.request;
    // API Gateway answers on its own domain: the app reads the viewer's host here.
    request.headers['x-forwarded-host'] = { value: request.headers.host.value };
    return request;
}
JS
        out=$(_sls_global_run "Create the CloudFront function" cloudfront create-function --name "cipi-${app}-host" \
            --function-config "$(jq -nc --arg c "Cipi: ${app} on $(_sls_instance_id)" '{Comment: $c, Runtime: "cloudfront-js-2.0"}')" \
            --function-code "fileb://${tmp}") || { rm -f "$tmp"; return 1; }
        rm -f "$tmp"
        etag=$(jq -r .ETag <<< "$out")
        out=$(_sls_global_run "Publish the CloudFront function" cloudfront publish-function --name "cipi-${app}-host" --if-match "$etag") || return 1
        cfarn=$(jq -r '.FunctionSummary.FunctionMetadata.FunctionARN' <<< "$out")
        _sls_state_update "$app" '.primary.cf_function_arn = $f' --arg f "$cfarn" || return 1
    fi

    oac=$(jq -r '.oac_id // empty' <<< "$p")
    if [[ -z "$oac" ]]; then
        out=$(_sls_global_run "Create the origin access control" cloudfront create-origin-access-control \
            --origin-access-control-config "$(jq -nc --arg n "cipi-${app}-$(_sls_instance_id)" '{Name: $n, Description: "Cipi assets", SigningProtocol: "sigv4", SigningBehavior: "always", OriginAccessControlOriginType: "s3"}')") || return 1
        oac=$(jq -r .OriginAccessControl.Id <<< "$out")
        _sls_state_update "$app" '.primary.oac_id = $o' --arg o "$oac" || return 1
    fi

    st=$(_sls_state "$app"); p=$(jq -c '.primary' <<< "$st")
    dist=$(jq -r '.distribution_id // empty' <<< "$p")
    if [[ -z "$dist" && "$(jq -r .status <<< "$cj")" == ISSUED ]]; then
        step "CloudFront distribution for ${app}..."
        b=$(jq -r .bucket <<< "$cfg")
        spec=$(jq -n --arg app "$app" --arg i "$(_sls_instance_id)" --arg c "cipi-${app}-$(date +%s)" --argjson d "$domains" \
            --arg cert "$cert" --arg api "$(jq -r .api_endpoint <<< "$p" | sed 's#^https://##')" \
            --arg bd "${b}.s3.${region}.amazonaws.com" --arg oac "$oac" --arg op "/assets/${app}" --arg ec2 "$origin" \
            --arg f "$cfarn" --argjson a "$(jq -c '.assets_resolved // []' <<< "$p")" --argjson r "$(jq -c '.routes_vps // []' <<< "$p")" \
            '{app: $app, instance: $i, caller: $c, aliases: $d, cert_arn: $cert, api_domain: $api, bucket_domain: $bd,
              oac_id: $oac, origin_path: $op, ec2_domain: $ec2, function_arn: $f, assets: $a, routes_vps: $r}')
        tmp=$(mktemp "${SLS_VAR}/dist.XXXXXX") || return 1
        _sls_py cf-config <<< "$spec" > "$tmp" || { rm -f "$tmp"; return 1; }
        out=$(_sls_global_run "Create the distribution" cloudfront create-distribution-with-tags --distribution-config-with-tags "file://${tmp}") || { rm -f "$tmp"; return 1; }
        rm -f "$tmp"
        _sls_state_update "$app" '.primary.distribution_id = $i | .primary.distribution_domain = $d | .primary.distribution_arn = $a' \
            --arg i "$(jq -r .Distribution.Id <<< "$out")" --arg d "$(jq -r .Distribution.DomainName <<< "$out")" \
            --arg a "$(jq -r .Distribution.ARN <<< "$out")" || return 1
        _sls_bucket_policy_sync || return 1
        _sls_assets_sync "$app" "$(_sls_release_dir "$app")" || return 1
    fi
    [[ "$quiet" == quiet ]] && return 0
    _sls_primary_show "$app"
}

# ACM takes a few seconds to name the validation records, and the owner of
# the domain a while to add them: asked again until the certificate is issued.
_sls_cert_refresh() {   # <app>
    local app="$1" p cj
    p=$(_sls_state "$app" | jq -c '.primary // {}')
    [[ -n "$(jq -r '.cert_arn // empty' <<< "$p")" && "$(jq -r '.cert_status // ""' <<< "$p")" != ISSUED ]] || return 0
    cj=$(_sls_cert_json "$(jq -r .cert_arn <<< "$p")" 2>/dev/null || true)
    [[ -n "$cj" ]] || return 0
    _sls_state_update "$app" '.primary.cert_status = $s | .primary.cert_records = $r' \
        --arg s "$(jq -r .status <<< "$cj")" --argjson r "$(jq -c .records <<< "$cj")" || true
}

_sls_primary_show() {   # <app>
    local app="$1" p
    _sls_cert_refresh "$app"
    p=$(_sls_state "$1" | jq -c '.primary // {}')
    echo ""
    echo -e "  ${BOLD}Primary${NC}  API $(jq -r '.api_endpoint // "-"' <<< "$p")"
    echo -e "  Certificate: $(jq -r '.cert_status // "-"' <<< "$p") for $(jq -r '(.domains // []) | join(", ")' <<< "$p")"
    if [[ "$(jq -r '.cert_status // ""' <<< "$p")" != ISSUED ]]; then
        echo -e "  ${YELLOW}Add these DNS records, then run sudo cipi serverless enable ${app} again:${NC}"
        jq -r '(.cert_records // [])[] | "    \(.type)  \(.name)  →  \(.value)"' <<< "$p"
    fi
    if [[ -n "$(jq -r '.distribution_id // empty' <<< "$p")" ]]; then
        echo -e "  CloudFront: https://$(jq -r .distribution_domain <<< "$p")  ${DIM}(try it before the cutover)${NC}"
        if [[ "$(jq -r '.live // false' <<< "$p")" == true ]]; then echo -e "  Traffic: ${GREEN}on Lambda${NC} (cut over)"
        else echo -e "  Traffic: on this server — ${CYAN}sudo cipi serverless cutover ${app}${NC} when the test URL works"; fi
    fi
}

# CloudFront first, it is what holds the rest: disabled, then deleted.
_sls_primary_teardown() {   # <app>
    local app="$1" p dist etag out cfg i
    p=$(_sls_state "$app" | jq -c '.primary // {}')
    dist=$(jq -r '.distribution_id // empty' <<< "$p")
    if [[ -n "$dist" ]]; then
        out=$(_sls_global cloudfront get-distribution-config --id "$dist" 2>/dev/null) || out=""
        if [[ -n "$out" ]]; then
            etag=$(jq -r .ETag <<< "$out")
            if [[ "$(jq -r .DistributionConfig.Enabled <<< "$out")" == true ]]; then
                step "Disabling the CloudFront distribution ${dist} (AWS takes several minutes)..."
                cfg=$(mktemp "${SLS_VAR}/dist.XXXXXX") || return 1
                jq '.DistributionConfig | .Enabled = false' <<< "$out" > "$cfg"
                etag=$(_sls_global_run "Disable the distribution" cloudfront update-distribution --id "$dist" --if-match "$etag" \
                    --distribution-config "file://${cfg}" | jq -r .ETag) || { rm -f "$cfg"; return 1; }
                rm -f "$cfg"
            fi
            _sls_global cloudfront wait distribution-deployed --id "$dist" >/dev/null 2>&1 || true
            etag=$(_sls_global cloudfront get-distribution --id "$dist" 2>/dev/null | jq -r .ETag)
            _sls_global_run "Delete the distribution" cloudfront delete-distribution --id "$dist" --if-match "$etag" >/dev/null || return 1
        fi
        _sls_state_update "$app" 'del(.primary.distribution_id, .primary.distribution_domain, .primary.distribution_arn)' || return 1
        _sls_bucket_policy_sync || true
    fi
    if [[ -n "$(jq -r '.cf_function_arn // empty' <<< "$p")" ]]; then
        etag=$(_sls_global cloudfront describe-function --name "cipi-${app}-host" 2>/dev/null | jq -r '.ETag // empty')
        [[ -n "$etag" ]] && { _sls_global cloudfront delete-function --name "cipi-${app}-host" --if-match "$etag" >/dev/null 2>&1 || warn "The CloudFront function cipi-${app}-host could not be deleted yet"; }
    fi
    if [[ -n "$(jq -r '.oac_id // empty' <<< "$p")" ]]; then
        etag=$(_sls_global cloudfront get-origin-access-control --id "$(jq -r .oac_id <<< "$p")" 2>/dev/null | jq -r '.ETag // empty')
        [[ -n "$etag" ]] && { _sls_global cloudfront delete-origin-access-control --id "$(jq -r .oac_id <<< "$p")" --if-match "$etag" >/dev/null 2>&1 || true; }
    fi
    if [[ -n "$(jq -r '.api_id // empty' <<< "$p")" ]]; then
        _aws apigatewayv2 delete-api --api-id "$(jq -r .api_id <<< "$p")" >/dev/null 2>&1 || true
        _aws lambda remove-permission --function-name "$(_sls_fn "$app" web)" --qualifier live --statement-id cipi-apigateway >/dev/null 2>&1 || true
    fi
    if [[ -n "$(jq -r '.cert_arn // empty' <<< "$p")" ]]; then
        # Free once CloudFront has let go of it.
        local gone=false
        for i in 1 2 3 4 5 6; do
            _sls_global acm delete-certificate --certificate-arn "$(jq -r .cert_arn <<< "$p")" >/dev/null 2>&1 && { gone=true; break; }
            sleep 10
        done
        [[ "$gone" == true ]] || warn "The certificate $(jq -r .cert_arn <<< "$p") is still in use by CloudFront: delete it in ACM (us-east-1) in a while"
    fi
    _aws s3 rm "s3://$(_sls_cfg | jq -r .bucket)/assets/${app}/" --recursive --only-show-errors >/dev/null 2>&1 || true
    _sls_state_update "$app" 'del(.primary)'
}

# ── enable / disable ─────────────────────────────────────────

_sls_csv_json() { jq -Rc 'split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != "")) | unique' <<< "${1:-}"; }

# The settings given, checked; on stdout the new .serverless (no state).
_sls_settings() {   # <app> <current json> — reads ARG_*
    local app="$1" cur="$2" mode mem to conc routes assets vps origin r
    mode="${ARG_mode:-$(jq -r '.mode // empty' <<< "$cur")}"
    [[ "$mode" == offload || "$mode" == primary ]] || { error "--mode=offload (some routes on Lambda) or --mode=primary (the whole app behind CloudFront)"; return 1; }
    mem="${ARG_memory:-$(jq -r '.memory // 1024' <<< "$cur")}"
    to="${ARG_timeout:-$(jq -r '.timeout // empty' <<< "$cur")}"
    [[ -n "$to" ]] || { [[ "$mode" == primary ]] && to=28 || to=30; }
    conc="${ARG_concurrency:-$(jq -r '.concurrency // 10' <<< "$cur")}"
    [[ "$mem" =~ ^[0-9]+$ ]] && (( mem >= 128 && mem <= 10240 )) || { error "--memory is 128 to 10240 (MB)"; return 1; }
    [[ "$conc" =~ ^[0-9]+$ ]] && (( conc >= 1 && conc <= 1000 )) || { error "--concurrency is 1 to 1000"; return 1; }
    [[ "$to" =~ ^[0-9]+$ ]] && (( to >= 1 )) || { error "--timeout is a number of seconds"; return 1; }
    if [[ "$mode" == offload ]] && (( to > 900 )); then error "--timeout is at most 900 seconds (Lambda)"; return 1; fi
    if [[ "$mode" == primary ]] && (( to > 28 )); then error "--timeout is at most 28 seconds in primary mode (API Gateway answers within 30)"; return 1; fi
    if [[ -n "${ARG_routes:-}" ]]; then routes=$(_sls_csv_json "$ARG_routes"); else routes=$(jq -c '.routes // []' <<< "$cur"); fi
    assets=$(jq -c '.primary.assets // []' <<< "$cur"); vps=$(jq -c '.primary.routes_vps // []' <<< "$cur"); origin=$(jq -r '.primary.origin // empty' <<< "$cur")
    [[ -n "${ARG_assets:-}" ]] && assets=$(_sls_csv_json "$ARG_assets")
    [[ -n "${ARG_routes_vps:-}" ]] && vps=$(_sls_csv_json "$ARG_routes_vps")
    [[ "${ARG_routes_vps:-}" == none ]] && vps='[]'
    [[ -n "${ARG_origin:-}" ]] && origin="$ARG_origin"
    if [[ "$mode" == offload ]]; then
        (( $(jq length <<< "$routes") >= 1 )) || { error "offload needs the routes to move: --routes=/pdf/,/exports/"; return 1; }
        (( $(jq length <<< "$routes") <= 10 )) || { error "At most 10 Lambda routes"; return 1; }
        declare -f _routes_check_path >/dev/null 2>&1 || source "${CIPI_LIB}/routes.sh"
        while IFS= read -r r; do
            [[ "$r" == /*/ && "$r" != / ]] || { error "Lambda route '${r}': a prefix such as /pdf/ (with the slashes)"; return 1; }
            _routes_valid_source_path "$r" || return 1
            _routes_check_path "$app" "$r" lambda || return 1
        done < <(jq -r '.[]' <<< "$routes")
    else
        routes='[]'
        while IFS= read -r r; do
            [[ -z "$r" ]] && continue
            [[ "$r" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*(/[A-Za-z0-9][A-Za-z0-9._-]*)*$ && "$r" != *..* ]] \
                || { error "--assets: '${r}' is a file or folder of public/ (build, favicon.ico)"; return 1; }
        done < <(jq -r '.[]' <<< "$assets")
        while IFS= read -r r; do
            [[ -z "$r" ]] && continue
            [[ "$r" =~ ^/[A-Za-z0-9._~+@:,=/-]+/$ && "$r" != *..* && "$r" != *//* ]] \
                || { error "--routes-vps: '${r}' is a prefix such as /exports/"; return 1; }
            [[ "$r" == /.well-known/* ]] && { error "--routes-vps: ${r} — /.well-known/acme-challenge/ goes to the server already"; return 1; }
        done < <(jq -r '.[]' <<< "$vps")
        (( $(jq length <<< "$assets") <= 20 && $(jq length <<< "$vps") <= 4 )) || { error "At most 20 assets and 4 prefixes back to the server"; return 1; }
        if [[ -n "$origin" ]]; then _aws_domain_ok "$origin" || { error "--origin: a hostname of this server (it must answer with the app's certificate)"; return 1; }; fi
    fi
    jq -n --arg m "$mode" --argjson mem "$mem" --argjson to "$to" --argjson c "$conc" --argjson r "$routes" \
        --argjson a "$assets" --argjson v "$vps" --arg o "$origin" '
        {mode: $m, memory: $mem, timeout: $to, concurrency: $c, routes: $r}
        + (if $m == "primary" then {primary: ({assets: $a, routes_vps: $v} + (if $o == "" then {} else {origin: $o} end))} else {} end)'
}

_sls_sudoers_write() {   # <app>
    local app="$1" f="${SLS_SUDOERS}/cipi-${1}-serverless" tmp
    tmp=$(mktemp) || return 1
    printf '%s ALL=(root) NOPASSWD: /usr/local/bin/cipi serverless deploy %s --auto\n' "$app" "$app" > "$tmp"
    if command -v visudo &>/dev/null && ! visudo -cf "$tmp" >/dev/null 2>&1; then rm -f "$tmp"; error "The sudoers rule for ${app} did not check"; return 1; fi
    install -m 440 "$tmp" "$f"; rm -f "$tmp"
}

_sls_enable() {
    local app="${1:-}"; shift || true
    unset ARG_mode ARG_memory ARG_timeout ARG_concurrency ARG_routes ARG_assets ARG_routes_vps ARG_origin ARG_nat 2>/dev/null || true
    parse_args "$@"
    [[ -n "$app" && "$app" != --* ]] || { error "Usage: sudo cipi serverless enable <app> --mode=offload --routes=/pdf/ | --mode=primary"; exit 1; }
    _aws_need_installed
    _sls_need_app "$app"
    local cur want before rel problems was_mode
    cur=$(_sls_state "$app"); was_mode=$(jq -r '.mode // empty' <<< "$cur")
    want=$(_sls_settings "$app" "$cur") || exit 1
    if [[ "$(jq -r '.primary.live // false' <<< "$cur")" == true && "$(jq -r .mode <<< "$want")" != primary ]]; then
        error "'${app}' is cut over to CloudFront — sudo cipi serverless failback ${app} first, and wait for DNS"
        exit 1
    fi
    rel=$(_sls_release_dir "$app") || { error "'${app}' has no release yet — deploy it first: sudo cipi deploy ${app}"; exit 1; }
    problems=$(_sls_code_problems "$app" "$rel")
    if [[ -n "$problems" ]]; then
        while IFS= read -r l; do error "$l"; done <<< "$problems"
        echo -e "  ${DIM}Add the packages, deploy, then enable Lambda: sudo cipi serverless doctor ${app}${NC}"
        exit 1
    fi
    if ! _sls_ready || [[ -n "${ARG_nat:-}" ]]; then
        ( _sls_setup ${ARG_nat:+--nat="$ARG_nat"} ) || exit 1
    else
        _sls_proxy_install || exit 1
    fi

    before=$(vault_read apps.json | jq -c --arg a "$app" '.[$a]')
    # The routes leave nginx before a mode without them is set up.
    if [[ "$was_mode" == offload && "$(jq -r .mode <<< "$want")" == primary ]]; then
        _sls_state_update "$app" '.routes = []' || exit 1
        _sls_vhost_apply "$app" "$before" || exit 1
        before=$(vault_read apps.json | jq -c --arg a "$app" '.[$a]')
    fi
    _sls_state_update "$app" '. + ($w | del(.primary)) | .primary = ((.primary // {}) + ($w.primary // {})) | if $w.mode == "offload" then del(.primary) else . end
        | .enabled_at = (.enabled_at // $t)' --argjson w "$want" --arg t "$(_sls_now)" || exit 1
    if [[ "$was_mode" == primary && "$(jq -r .mode <<< "$want")" == offload ]]; then
        _sls_primary_teardown "$app" || true
    fi
    _sls_sudoers_write "$app" || exit 1

    step "Deploying release $(basename "$rel") of '${app}' to Lambda..."
    if ! _sls_deploy "$app" --force; then
        error "Lambda is enabled for '${app}', but nothing went live — fix what is above, then: sudo cipi serverless deploy ${app}"
        exit 1
    fi
    if [[ "$(jq -r .mode <<< "$want")" == offload ]]; then
        _sls_vhost_apply "$app" "$before" || { error "nginx refused the Lambda routes — they are not live"; exit 1; }
        success "Lambda routes of '${app}': $(jq -r '.routes | join(", ")' <<< "$want")"
    else
        _sls_primary_assets_resolve "$app" "$rel" || exit 1
        _sls_primary_ensure "$app" || exit 1
    fi
    log_action "SERVERLESS ENABLE: ${app} mode=$(jq -r .mode <<< "$want")$([[ "$(jq -r .mode <<< "$want")" == offload ]] && echo " routes=$(jq -r '.routes | join(",")' <<< "$want")")"
    cipi_notify \
        "Cipi Lambda on: ${app} on $(hostname)" \
        "Lambda (Bref) is on for ${app}.\n\nServer: $(hostname)\nMode: $(jq -r .mode <<< "$want")\n$([[ "$(jq -r .mode <<< "$want")" == offload ]] && echo "Routes: $(jq -r '.routes | join(", ")' <<< "$want")\n")Version: $(_sls_state "$app" | jq -r '.version // "-"')\nTime: $(notify_now)" \
        serverless_change
}

_sls_disable() {
    local app="${1:-}" st before fn
    [[ -n "$app" ]] || { error "Usage: sudo cipi serverless disable <app>"; exit 1; }
    _aws_app_ok "$app" && app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    st=$(_sls_state "$app")
    [[ -n "$(jq -r '.mode // empty' <<< "$st")" ]] || { info "Lambda is not on for '${app}'"; return 0; }
    if [[ "$(jq -r '.primary.live // false' <<< "$st")" == true ]]; then
        error "'${app}' is cut over to CloudFront — sudo cipi serverless failback ${app} first, and wait for DNS to move back"
        exit 1
    fi
    _aws_need_installed
    # Traffic first: nginx stops sending the routes to Lambda.
    before=$(vault_read apps.json | jq -c --arg a "$app" '.[$a]')
    if [[ "$(jq -r .mode <<< "$st")" == offload && "$(jq '.routes | length' <<< "$st")" -gt 0 ]]; then
        _sls_state_update "$app" '.routes = []' || exit 1
        _sls_vhost_apply "$app" "$before" || exit 1
    fi
    _sls_state_update "$app" 'del(.version)' || exit 1
    _sls_proxy_config_sync
    [[ "$(jq -r .mode <<< "$st")" == primary ]] && { _sls_primary_teardown "$app" || warn "Some CloudFront resources were left: sudo cipi serverless disable ${app} again later"; }
    for fn in "$(_sls_fn "$app" web)" "$(_sls_fn "$app" artisan)"; do
        if _aws lambda get-function --function-name "$fn" >/dev/null 2>&1; then
            step "Deleting ${fn}..."
            _sls_run "Delete ${fn}" lambda delete-function --function-name "$fn" >/dev/null || exit 1
        fi
        _aws logs delete-log-group --log-group-name "/aws/lambda/${fn}" >/dev/null 2>&1 || true
    done
    local role; role=$(_sls_role "$app")
    if _aws iam get-role --role-name "$role" >/dev/null 2>&1; then
        _aws iam delete-role-policy --role-name "$role" --policy-name cipi-lambda >/dev/null 2>&1 || true
        _sls_run "Delete the role ${role}" iam delete-role --role-name "$role" >/dev/null || exit 1
    fi
    local names
    names=$(_aws ssm get-parameters-by-path --path "$(_sls_ssm_prefix "$app")" --recursive 2>/dev/null | jq -r '.Parameters[].Name' | xargs -n 10 2>/dev/null || true)
    # shellcheck disable=SC2086
    while IFS= read -r chunk; do [[ -n "$chunk" ]] && { _aws ssm delete-parameters --names $chunk >/dev/null 2>&1 || true; }; done <<< "$names"
    _aws s3 rm "s3://$(_sls_cfg | jq -r .bucket)/artifacts/${app}/" --recursive --only-show-errors >/dev/null 2>&1 || true
    rm -f "${SLS_SUDOERS}/cipi-${app}-serverless" "${SLS_VAR}/${app}.lock"
    vault_read apps.json | jq --arg a "$app" 'del(.[$a].serverless)' | vault_write apps.json
    ensure_apps_json_api_access
    _sls_proxy_config_sync
    _sls_host_sync
    log_action "SERVERLESS DISABLE: ${app}"
    cipi_notify "Cipi Lambda off: ${app} on $(hostname)" \
        "Lambda is off for ${app}: its functions, parameters and routes are removed; the app runs on this server only.\n\nServer: $(hostname)\nTime: $(notify_now)" serverless_change
    success "Lambda off for '${app}' — it runs on this server only"
}

# ── status / doctor ──────────────────────────────────────────

_sls_app_json() {   # <app>
    local app="$1" st alias=""
    [[ "$(_sls_state "$app" | jq -r '.mode // empty')" == primary ]] && _sls_cert_refresh "$app"
    st=$(_sls_state "$app")
    [[ -n "$(jq -r '.mode // empty' <<< "$st")" ]] && alias=$(_sls_alias_version "$(_sls_fn "$app" web)")
    jq -n --arg a "$app" --argjson st "$st" --arg al "$alias" --arg rel "$(basename "$(_sls_release_dir "$app" 2>/dev/null || echo "")")" \
          --arg fw "$(_sls_fn "$app" web)" --arg fa "$(_sls_fn "$app" artisan)" '
      {app: $a, enabled: (($st.mode // "") != ""), mode: ($st.mode // null),
       memory: ($st.memory // null), timeout: ($st.timeout // null), concurrency: ($st.concurrency // null),
       concurrency_reserved: ($st.concurrency_reserved // null),
       routes: ($st.routes // []), version: ($st.version // null), alias_version: (if $al == "" then null else $al end),
       release: ($st.release // null), release_on_ec2: (if $rel == "" then null else $rel end),
       in_sync: (($st.release // "") == $rel), deployed_at: ($st.deployed_at // null),
       php: ($st.php // null), arch: ($st.arch // null), layer: ($st.layer // null),
       functions: {web: $fw, artisan: $fa}, ports: ($st.ports // []),
       env: {synced_at: ($st.env_synced_at // null), ssm: ($st.env_counts.ssm // null), inline: ($st.env_counts.inline // null)},
       versions: ($st.versions // {}),
       primary: (if ($st.mode // "") == "primary" then ($st.primary // {} | {domains, origin, assets, routes_vps, api_endpoint,
         cert_status, cert_records, distribution_id, distribution_domain, live: (.live // false), cutover_at, failback_at}) else null end)}'
}

_sls_server_json() {
    local c proxy=false
    c=$(_sls_cfg)
    systemctl is-active --quiet cipi-lambda-proxy.socket 2>/dev/null && proxy=true
    jq -n --argjson c "$c" --argjson proxy "$proxy" --argjson apps "$(vault_read apps.json | jq -c '[to_entries[] | select((.value.serverless.mode // "") != "")
            | {app: .key, mode: .value.serverless.mode, version: (.value.serverless.version // null), routes: (.value.serverless.routes // []),
               live: (.value.serverless.primary.live // false)}]')" '
      {setup: (($c.subnet // "") != ""), nat: ($c.nat // null), vpc: ($c.vpc // null), subnet: ($c.subnet // null),
       cidr: ($c.cidr // null), private_ip: ($c.ip // null), bucket: ($c.bucket // null), proxy: $proxy,
       ports: ($c.ports // []), setup_at: ($c.setup_at // null), apps: $apps}'
}

_sls_status() {
    local app="" a json
    for a in "$@"; do [[ "$a" == --* ]] || app="$a"; done
    unset ARG_json 2>/dev/null || true
    parse_args "$@"
    json="${ARG_json:-false}"
    if [[ -n "$app" ]]; then
        _aws_app_ok "$app" && app_exists "$app" || { error "App '${app}' not found"; exit 1; }
        if [[ "$json" == true ]]; then
            if _aws_installed; then _sls_app_json "$app"; else jq -n --arg a "$app" '{app: $a, enabled: false}'; fi
            return 0
        fi
        local j; j=$(_sls_app_json "$app")
        if [[ "$(jq -r .enabled <<< "$j")" != true ]]; then
            echo -e "  Lambda: ${DIM}off for ${app} — sudo cipi serverless enable ${app} --mode=offload --routes=/pdf/${NC}"
            return 0
        fi
        echo -e "\n${BOLD}Lambda — ${app}${NC}  ${DIM}($(jq -r .mode <<< "$j"), $(_aws_region))${NC}"
        echo -e "  Version $(jq -r '.alias_version // "-"' <<< "$j") live · release $(jq -r '.release // "-"' <<< "$j") · deployed $(jq -r '.deployed_at // "-"' <<< "$j")"
        if [[ "$(jq -r .in_sync <<< "$j")" != true ]]; then
            echo -e "  ${YELLOW}EC2 runs release $(jq -r '.release_on_ec2 // "-"' <<< "$j") — sudo cipi serverless deploy ${app}${NC}"
        fi
        echo -e "  $(jq -r '.functions.web' <<< "$j") · $(jq -r .memory <<< "$j") MB · $(jq -r .timeout <<< "$j") s · concurrency $(jq -r .concurrency <<< "$j")$([[ "$(jq -r .concurrency_reserved <<< "$j")" == false ]] && echo " (not reserved: the account's quota is too low)") · PHP $(jq -r '.php // "-"' <<< "$j") $(jq -r '.arch // ""' <<< "$j")"
        echo -e "  Environment: $(jq -r '.env.ssm // 0' <<< "$j") secrets in SSM, $(jq -r '.env.inline // 0' <<< "$j") inline · synced $(jq -r '.env.synced_at // "-"' <<< "$j")"
        [[ "$(jq -r .mode <<< "$j")" == offload ]] && echo -e "  Routes on Lambda: $(jq -r '.routes | join(", ")' <<< "$j")"
        [[ "$(jq -r .mode <<< "$j")" == primary ]] && _sls_primary_show "$app"
        echo ""
        return 0
    fi
    if [[ "$json" == true ]]; then _sls_server_json; return 0; fi
    if ! _sls_ready; then
        echo -e "  Lambda: ${DIM}not set up — sudo cipi serverless setup (needs sudo cipi aws install first)${NC}"
        return 0
    fi
    local s; s=$(_sls_server_json)
    echo -e "\n${BOLD}Lambda${NC}"
    echo -e "  Subnet $(jq -r .subnet <<< "$s") ($(jq -r .cidr <<< "$s")) · NAT: $(jq -r .nat <<< "$s") · bucket $(jq -r .bucket <<< "$s")"
    echo -e "  Proxy: $([[ "$(jq -r .proxy <<< "$s")" == true ]] && echo "${GREEN}on${NC}" || echo "${RED}off${NC}") · ports open to the functions: $(jq -r '.ports | map(tostring) | join(", ") | if . == "" then "none" else . end' <<< "$s")"
    jq -r '.apps[] | "  \(.app)  \(.mode)  version \(.version // "-")\(if .mode == "offload" then "  " + (.routes | join(", ")) else (if .live then "  cut over" else "" end) end)"' <<< "$s"
    echo ""
}

_sls_doctor() {
    local app="" a
    for a in "$@"; do [[ "$a" == --* ]] || app="$a"; done
    unset ARG_json ARG_mode 2>/dev/null || true
    parse_args "$@"
    [[ -n "$app" ]] || { error "Usage: sudo cipi serverless doctor <app> [--mode=primary] [--json]"; exit 1; }
    _aws_app_ok "$app" && app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    local -a C=()
    _chk() { C+=("${1}"$'\t'"${2}"$'\t'"${3:-}"); }
    local st mode rel vals php p kind
    st=$(_sls_state "$app")
    mode="${ARG_mode:-$(jq -r '.mode // "offload"' <<< "$st")}"
    kind=$(app_kind "$app"); php=$(app_get "$app" php)
    if [[ "$kind" == laravel ]]; then _chk ok "Laravel app"; else _chk fail "a ${kind} app" "Lambda (Bref) is for Laravel apps"; fi
    if _sls_php_ok "$php" "$(_sls_release_dir "$app" 2>/dev/null)"; then _chk ok "PHP ${php} (Bref has a layer for it)"
    else _chk fail "PHP ${php:-?}" "Bref has no layer for it (vendor/bref/bref/layers.json): sudo cipi app edit ${app} --php=8.4"; fi
    if _aws_installed; then _chk ok "AWS set up"; else _chk fail "AWS not set up" "sudo cipi aws policy, then sudo cipi aws install"; fi
    if _aws_installed && _sls_ready; then _chk ok "Lambda set up on this server ($(_sls_cfg | jq -r .nat) NAT)"
    else _chk info "Lambda not set up on this server yet" "sudo cipi serverless setup (enable does it too)"; fi
    if rel=$(_sls_release_dir "$app"); then
        while IFS= read -r p; do [[ -n "$p" ]] && _chk fail "$p"; done <<< "$(_sls_code_problems "$app" "$rel")"
        [[ -z "$(_sls_code_problems "$app" "$rel")" ]] && _chk ok "bref/bref 3, bref/laravel-bridge, bref/secrets-loader"
        local fwv; fwv=$(jq -r '[(.packages // [])[] | select(.name == "laravel/framework") | .version][0] // empty' "${rel}/composer.lock" 2>/dev/null)
        if [[ -n "$fwv" ]]; then
            if [[ "${fwv#v}" =~ ^([0-9]+)\. ]] && (( BASH_REMATCH[1] >= 10 )); then _chk ok "laravel/framework ${fwv}"; else _chk fail "laravel/framework ${fwv}" "bref/laravel-bridge 3 needs Laravel 10 or later"; fi
        fi
        if vals=$(_sls_env_read "$app" "$rel" 2>/dev/null); then
            local sd cs dbc qc fs
            sd=$(jq -r '.SESSION_DRIVER // "database"' <<< "$vals"); cs=$(jq -r '.CACHE_STORE // .CACHE_DRIVER // "database"' <<< "$vals")
            dbc=$(jq -r '.DB_CONNECTION // "sqlite"' <<< "$vals"); qc=$(jq -r '.QUEUE_CONNECTION // "database"' <<< "$vals"); fs=$(jq -r '.FILESYSTEM_DISK // "local"' <<< "$vals")
            local sev=warn; [[ "$mode" == primary ]] && sev=fail
            if [[ "$sd" == file || "$sd" == array ]]; then _chk "$sev" "SESSION_DRIVER=${sd}" "each Lambda instance has its own /tmp: a user signed in on the server is a stranger there — database or redis"
            else _chk ok "SESSION_DRIVER=${sd}"; fi
            if [[ "$cs" == file || "$cs" == array ]]; then _chk "$sev" "CACHE_STORE=${cs}" "not shared with the server — database or redis"; else _chk ok "CACHE_STORE=${cs}"; fi
            if [[ "$dbc" == sqlite ]]; then _chk fail "DB_CONNECTION=sqlite" "a file on this server's disk: Lambda cannot open it — MariaDB, MySQL or PostgreSQL"
            elif declare -F _aws_state >/dev/null && [[ "$(_aws_state "$app" 2>/dev/null | jq -r '.database.attached // false' 2>/dev/null)" == true ]]; then
                _chk ok "DB_CONNECTION=${dbc} (on RDS, which lets the functions in)"
            else _chk ok "DB_CONNECTION=${dbc} (reached on the server's private address)"; fi
            [[ -n "$(jq -r '.DB_SOCKET // empty' <<< "$vals")" ]] && _chk fail "DB_SOCKET is set" "a Unix socket of this server: leave it empty, DB_HOST=127.0.0.1"
            [[ "$qc" == sync ]] && _chk info "QUEUE_CONNECTION=sync" "jobs dispatched on Lambda run inside the request"
            if [[ "$fs" == local || "$fs" == public ]]; then
                _chk "$([[ "$mode" == primary ]] && echo warn || echo info)" "FILESYSTEM_DISK=${fs}" "what a route on Lambda writes there is lost with the instance — sudo cipi aws storage ${app} on"
            fi
            local plan pdir
            pdir=$(mktemp -d)
            plan=$(jq -n --argjson v "$vals" --arg p "/cipi/${app}/" --argjson prev "$(jq -c '.env_hash // {}' <<< "$st")" \
                --arg ip "$( (_aws_installed && _sls_cfg | jq -r '.ip // empty') 2>/dev/null || true)" \
                '{values: $v, prefix: $p, previous: $prev, private_ip: (if $ip == "" then "10.0.0.1" else $ip end), fixed: {LOG_CHANNEL: "stderr", BREF_RUNTIME: "Bref\\FpmRuntime\\Main", BREF_BINARY_RESPONSES: "1", CIPI_RELEASE: "0000000000"}}' \
                | _sls_py env-plan "$pdir" 2>/dev/null || echo '{}')
            rm -rf "$pdir"
            if [[ "$(jq -r '.fits // empty' <<< "$plan")" == false ]]; then _chk fail "environment of $(jq -r .bytes <<< "$plan") bytes" "Lambda takes 4096: remove unused keys from .env ($(jq -r '.biggest | join(", ")' <<< "$plan"))"
            elif [[ -n "$(jq -r '.bytes // empty' <<< "$plan")" ]]; then _chk ok "environment: $(jq -r .bytes <<< "$plan") of 4096 bytes ($(jq -r .ssm <<< "$plan") secrets in SSM)"; fi
            if [[ -n "$(jq -r '.env_revision // empty' <<< "$st")" ]] && [[ "$(jq -r '.variables.CIPI_ENV_REVISION // ""' <<< "$plan")" != "$(jq -r '.env_revision' <<< "$st")" ]]; then
                _chk warn ".env changed since the last sync" "sudo cipi serverless env sync ${app}"
            fi
        else
            _chk warn ".env could not be read with the app's phpdotenv" "is the release complete (vendor/)?"
        fi
        local mb; mb=$(du -sm "${rel}/vendor" 2>/dev/null | cut -f1)
        if [[ -n "$mb" ]]; then
            if (( mb > 150 )); then _chk warn "vendor/ is ${mb} MB" "Lambda takes 250 MB with the layer: trim the AWS SDK (Aws\\Script\\Composer\\Composer::removeUnusedServices)"
            else _chk ok "vendor/ is ${mb} MB"; fi
        fi
        if [[ "$mode" == primary ]]; then
            if grep -rqsE "temporary_file_upload|'disk'\s*=>\s*null" "${rel}/config/livewire.php" 2>/dev/null; then
                _chk info "Livewire uploads" "point temporary_file_upload.disk at s3 (6 MB per request through API Gateway)"
            fi
            grep -qsE 'trustHosts|TrustHosts' "${rel}/bootstrap/app.php" "${rel}/app/Http/Kernel.php" 2>/dev/null \
                || _chk info "trustHosts" "API Gateway is reachable on its own domain too: ->trustHosts(at: ['your-domain']) in bootstrap/app.php"
            [[ -n "$(app_get "$app" reverb)" ]] && _chk warn "Reverb" "WebSockets stay on this server: serve them on a subdomain that does not move"
        fi
    else
        _chk fail "no release on disk" "sudo cipi deploy ${app}"
    fi
    if [[ -n "$(jq -r '.mode // empty' <<< "$st")" ]] && _aws_installed; then
        local alias; alias=$(_sls_alias_version "$(_sls_fn "$app" web)")
        if [[ -n "$alias" ]]; then _chk ok "version ${alias} live on Lambda"; else _chk fail "no version live on Lambda" "sudo cipi serverless deploy ${app}"; fi
        [[ "$(jq -r '.release // ""' <<< "$st")" == "$(basename "${rel:-x}")" ]] || _chk warn "Lambda runs release $(jq -r '.release // "-"' <<< "$st"), EC2 $(basename "${rel:-?}")" "sudo cipi serverless deploy ${app}"
        if [[ "$(jq -r .mode <<< "$st")" == offload ]]; then
            if systemctl is-active --quiet cipi-lambda-proxy.socket 2>/dev/null; then _chk ok "proxy on"; else _chk fail "proxy off" "sudo cipi serverless setup"; fi
        fi
        if [[ "$(jq -r .mode <<< "$st")" == primary ]]; then
            local cs2; cs2=$(jq -r '.primary.cert_status // "-"' <<< "$st")
            [[ "$cs2" == ISSUED ]] && _chk ok "certificate issued" || _chk warn "certificate ${cs2}" "add the DNS records: sudo cipi serverless status ${app}"
            [[ -n "$(jq -r '.primary.distribution_id // empty' <<< "$st")" ]] && _chk ok "CloudFront $(jq -r .primary.distribution_domain <<< "$st")" || _chk info "no distribution yet" "once the certificate is issued: sudo cipi serverless enable ${app}"
            [[ "$(_sls_primary_domains "$app")" == "$(jq -c '.primary.domains // []' <<< "$st")" ]] || _chk warn "the app's domains changed" "the certificate and CloudFront have $(jq -r '.primary.domains | join(", ")' <<< "$st") — disable and enable again to change them"
        fi
    fi
    if [[ "${ARG_json:-false}" == true ]]; then
        printf '%s\n' "${C[@]}" | jq -R -s --arg a "$app" --arg m "$mode" '
          split("\n") | map(select(. != "") | split("\t") | {status: .[0], item: .[1], hint: (.[2] // "")}) as $c
          | {app: $a, mode: $m, ok: ([$c[] | select(.status == "fail")] | length == 0), checks: $c}'
        return 0
    fi
    echo -e "\n${BOLD}Lambda doctor — ${app}${NC} ${DIM}(${mode})${NC}"
    local fails=0 line s item hint
    for line in "${C[@]}"; do
        IFS=$'\t' read -r s item hint <<< "$line"
        case "$s" in
            ok)   echo -e "  ${GREEN}✓${NC} ${item}" ;;
            fail) echo -e "  ${RED}✗${NC} ${item}$([[ -n "$hint" ]] && echo " — ${hint}")"; fails=$((fails + 1)) ;;
            warn) echo -e "  ${YELLOW}!${NC} ${item}$([[ -n "$hint" ]] && echo " — ${hint}")" ;;
            *)    echo -e "  ${DIM}•${NC} ${item}$([[ -n "$hint" ]] && echo ": ${hint}")" ;;
        esac
    done
    echo ""
    if (( fails == 0 )); then success "Nothing in the way"; else warn "${fails} thing(s) to fix first (above)"; fi
    return 0
}

# ── env, logs, run ───────────────────────────────────────────

_sls_need_enabled() {   # <app>
    local app="${1:-}"
    _aws_app_ok "$app" && app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    _sls_enabled "$app" || { error "Lambda is not on for '${app}' — sudo cipi serverless enable ${app}"; exit 1; }
    _sls_need_ready
}

# A new .env reaches Lambda as a new version: the cold starts read SSM.
_sls_env_cmd() {
    local sub="${1:-}" app="${2:-}"
    [[ "$sub" == sync ]] || { error "Usage: sudo cipi serverless env sync <app>"; exit 1; }
    _sls_need_enabled "$app"
    _sls_deploy "$app" --force || exit 1
}

_sls_logs() {
    local app="" a fn
    for a in "$@"; do [[ "$a" == --* ]] || app="$a"; done
    unset ARG_since ARG_follow ARG_function 2>/dev/null || true
    parse_args "$@"
    _sls_need_enabled "$app"
    fn=$(_sls_fn "$app" "${ARG_function:-web}")
    [[ "${ARG_function:-web}" == web || "${ARG_function:-}" == artisan ]] || { error "--function is web or artisan"; exit 1; }
    [[ "${ARG_since:-1h}" =~ ^[0-9]+[smhdw]$ ]] || { error "--since is like 30m, 2h, 1d"; exit 1; }
    local f=()
    [[ "${ARG_follow:-}" == true ]] && f=(--follow)
    _aws logs tail "/aws/lambda/${fn}" --since "${ARG_since:-1h}" --format short "${f[@]}"
}

# artisan on Lambda: the console function, given the live release when it
# has another one.
_sls_run_cmd() {
    local app="${1:-}"; shift || true
    [[ "${1:-}" == "--" ]] && shift
    (( $# > 0 )) || { error "Usage: sudo cipi serverless run <app> -- <artisan arguments>"; exit 1; }
    _sls_need_enabled "$app"
    local fn st rel relname cur role layer key zip pack out ev payload rc=0
    fn=$(_sls_fn "$app" artisan); st=$(_sls_state "$app")
    rel=$(_sls_release_dir "$app") || { error "No release"; exit 1; }; relname=$(basename "$rel")
    cur=$(_aws lambda get-function-configuration --function-name "$fn" 2>/dev/null | jq -r '.Environment.Variables.CIPI_RELEASE // empty')
    if [[ "$cur" != "$relname" ]]; then
        step "Preparing ${fn} with release ${relname}..."
        install -d -m 700 "$SLS_VAR" "${SLS_VAR}/build"
        _sls_env_sync_inner "$app" "$rel" 'Bref\ConsoleRuntime\Main' "$relname" || exit 1
        role=$(_sls_role_ensure "$app") || exit 1
        _sls_groups_ensure "$app" || exit 1
        layer=$(_sls_layer "$rel" "$(app_get "$app" php)" "$(_sls_cfg | jq -r '.arch // "x86_64"')") || { error "No Bref layer"; exit 1; }
        zip="${SLS_VAR}/build/${app}-${relname}-artisan.zip"
        pack=$(_sls_py package "$rel" "$zip" --ext "$(_sls_extensions "$rel" "$(_sls_env_read "$app" "$rel" 2>/dev/null || echo '{}')")") || exit 1
        key="artifacts/${app}/${relname}-artisan-$(date +%s).zip"
        _sls_run "Upload the package" s3 cp "$zip" "s3://$(_sls_cfg | jq -r .bucket)/${key}" --only-show-errors >/dev/null || { rm -f "$zip"; exit 1; }
        rm -f "$zip"
        _sls_fn_apply "$app" "$fn" artisan "$role" "$layer" "$(_sls_cfg | jq -r '.arch // "x86_64"')" \
            "$(jq -r '.memory // 1024' <<< "$st")" 900 "$key" "$SLS_ENV_FILE" || { rm -f "$SLS_ENV_FILE"; exit 1; }
        rm -f "$SLS_ENV_FILE"
    fi
    payload=$(python3 -I -c 'import json, shlex, sys; print(json.dumps(" ".join(shlex.quote(a) for a in sys.argv[1:])))' "$@")
    ev=$(mktemp "${SLS_VAR}/run.XXXXXX"); printf '%s' "$payload" > "$ev"
    out=$(_sls_run "Invoke ${fn}" lambda invoke --function-name "$fn" --payload "fileb://${ev}" --cli-read-timeout 0 "${ev}.out") || { rm -f "$ev" "${ev}.out"; exit 1; }
    if [[ -n "$(jq -r '.FunctionError // empty' <<< "$out")" ]]; then
        jq -r '.errorMessage // .' "${ev}.out" 2>/dev/null || cat "${ev}.out"
        rc=1
    else
        jq -r '.output // .' "${ev}.out" 2>/dev/null || cat "${ev}.out"
    fi
    rm -f "$ev" "${ev}.out"
    log_action "SERVERLESS RUN: ${app} artisan $1"
    return "$rc"
}

# ── cutover / failback / eject ───────────────────────────────

_sls_cutover() {
    local app="${1:-}" st p dist status code url path expect
    _sls_need_enabled "$app"
    st=$(_sls_state "$app"); p=$(jq -c '.primary // {}' <<< "$st")
    [[ "$(jq -r .mode <<< "$st")" == primary ]] || { error "'${app}' is in offload mode: its traffic already reaches this server, nothing to cut over"; exit 1; }
    [[ "$(jq -r '.cert_status // ""' <<< "$p")" == ISSUED ]] || { error "The certificate is not issued yet — sudo cipi serverless status ${app} shows the DNS records"; exit 1; }
    dist=$(jq -r '.distribution_id // empty' <<< "$p")
    [[ -n "$dist" ]] || { error "No CloudFront distribution yet — sudo cipi serverless enable ${app}"; exit 1; }
    status=$(_sls_global cloudfront get-distribution --id "$dist" 2>/dev/null | jq -r '.Distribution.Status // empty')
    [[ "$status" == Deployed ]] || { error "CloudFront is still deploying the distribution (${status:-unknown}) — try again in a few minutes"; exit 1; }
    url=$(app_get "$app" health_url); expect=$(app_get "$app" health_expect)
    path="/${url#*://*/}"; [[ -n "$url" && "${url#*://}" == */* ]] || path="/up"
    [[ -n "$expect" ]] || expect=200
    code=$(curl --noproxy '*' -sS -o /dev/null -m 30 -w '%{http_code}' "https://$(jq -r .distribution_domain <<< "$p")${path}" 2>/dev/null || echo 000)
    if [[ "$code" != "$expect" ]]; then
        error "https://$(jq -r .distribution_domain <<< "$p")${path} answered ${code}, expected ${expect} — not cutting over (sudo cipi health set ${app} --url=… sets the path)"
        exit 1
    fi
    success "CloudFront answers: ${path} → ${code}"
    echo ""
    echo -e "${BOLD}Point the app's names at CloudFront${NC} (lower the TTL first if it is long):"
    jq -r --arg d "$(jq -r .distribution_domain <<< "$p")" '.domains[] | "  CNAME  \(.)  →  \($d)"' <<< "$p"
    echo -e "  ${DIM}An apex name (example.com) cannot be a CNAME: an ALIAS/ANAME record, a flattened CNAME (Cloudflare, DNS only), or Route 53 alias.${NC}"
    echo -e "  ${DIM}On Cloudflare: DNS only (grey cloud) — CloudFront is the CDN here.${NC}"
    echo -e "  ${DIM}Back to this server at any time: sudo cipi serverless failback ${app}${NC}"
    _sls_state_update "$app" '.primary.live = true | .primary.cutover_at = $t' --arg t "$(_sls_now)" || exit 1
    log_action "SERVERLESS CUTOVER: ${app} → $(jq -r .distribution_domain <<< "$p")"
    cipi_notify "Cipi cutover: ${app} to CloudFront on $(hostname)" \
        "${app} is cut over to CloudFront (DNS records printed at the shell).\n\nServer: $(hostname)\nCloudFront: $(jq -r .distribution_domain <<< "$p")\nTime: $(notify_now)\n\nBack: sudo cipi serverless failback ${app}" serverless_change
}

_sls_failback() {
    local app="${1:-}" st ip6 ip4
    _sls_need_enabled "$app"
    st=$(_sls_state "$app")
    [[ "$(jq -r .mode <<< "$st")" == primary ]] || { error "'${app}' is in offload mode: nothing to fail back"; exit 1; }
    ip4=$(_aws_imds "meta-data/public-ipv4" 2>/dev/null || true)
    ip6=$(_aws_imds "meta-data/ipv6" 2>/dev/null || true)
    echo -e "${BOLD}Point the app's names back at this server${NC} — it serves the current release already:"
    [[ -n "$ip4" ]] || ip4="<the public IPv4 of this server>"
    jq -r --arg ip "$ip4" '(.primary.domains // [])[] | "  A     \(.)  →  \($ip)"' <<< "$st"
    [[ -n "$ip6" ]] && jq -r --arg ip "$ip6" '(.primary.domains // [])[] | "  AAAA  \(.)  →  \($ip)"' <<< "$st"
    echo -e "  ${DIM}CloudFront keeps answering for those who still have the old records, until their TTL ends.${NC}"
    _sls_state_update "$app" '.primary.live = false | .primary.failback_at = $t' --arg t "$(_sls_now)" || exit 1
    log_action "SERVERLESS FAILBACK: ${app}"
    cipi_notify "Cipi failback: ${app} back to $(hostname)" \
        "${app}: DNS back to this server (records printed at the shell).\n\nServer: $(hostname)\nTime: $(notify_now)" serverless_change
}

_sls_eject() {
    local app="${1:-}" st cfg vals plan spec
    _sls_need_enabled "$app"
    st=$(_sls_state "$app"); cfg=$(_sls_cfg)
    vals=$(_sls_env_read "$app" "$(_sls_release_dir "$app")") || { error "The .env could not be read"; exit 1; }
    plan=$(jq -n --argjson v "$vals" --arg p "$(_sls_ssm_prefix "$app")" --arg ip "$(jq -r .ip <<< "$cfg")" \
        '{values: $v, prefix: $p, private_ip: $ip, fixed: {LOG_CHANNEL: "stderr", BREF_BINARY_RESPONSES: "1"}}' \
        | _sls_py env-plan "$(mktemp -d "${SLS_VAR}/eject.XXXXXX")") || exit 1
    rm -rf "${SLS_VAR}"/eject.*
    spec=$(jq -n --arg app "$app" --arg r "$(_aws_region)" --arg arch "$(jq -r '.arch // "x86_64"' <<< "$cfg")" \
        --argjson env "$(jq -c '.variables | del(.CIPI_ENV_REVISION)' <<< "$plan")" --arg sg "$(jq -r .sg_lambda <<< "$cfg")" \
        --arg sn "$(jq -r .subnet <<< "$cfg")" --argjson stm "$(_sls_role_policy "$app" | jq -c '.Statement | map(del(.Sid, .Condition))')" \
        --arg php "$(app_get "$app" php)" --argjson st "$st" '
        {app: $app, service: ("cipi-" + $app), region: $r, arch: $arch, env: $env, security_group: $sg, subnet: $sn,
         statements: $stm, php: $php, memory: ($st.memory // 1024), timeout: ($st.timeout // 30),
         concurrency: ($st.concurrency // 10), mode: $st.mode, routes: ($st.routes // [])}')
    _sls_py eject <<< "$spec"
}

# ── uninstall ────────────────────────────────────────────────

_sls_uninstall() {
    _sls_refuse_panel "Removing Lambda from the server"
    _aws_need_installed
    local apps cfg left=() enis
    apps=$(_sls_apps | paste -sd' ' -)
    [[ -z "$apps" ]] || { error "These apps still use Lambda: ${apps} — sudo cipi serverless disable <app> first"; exit 1; }
    cfg=$(_sls_cfg)
    [[ "$cfg" != '{}' ]] || { info "Lambda is not set up on this server"; return 0; }
    step "Proxy and ports..."
    systemctl disable --now cipi-lambda-proxy.socket cipi-lambda-proxy.service >/dev/null 2>&1 || true
    rm -f "${SLS_UNITS}/cipi-lambda-proxy.socket" "${SLS_UNITS}/cipi-lambda-proxy.service"
    _sls_host_sync
    systemctl daemon-reload >/dev/null 2>&1 || true
    if [[ -n "$(jq -r '.invoke_user // empty' <<< "$cfg")" ]]; then
        local u k; u=$(jq -r .invoke_user <<< "$cfg")
        if _aws iam get-user --user-name "$u" >/dev/null 2>&1; then
            while IFS= read -r k; do [[ -n "$k" ]] && { _aws iam delete-access-key --user-name "$u" --access-key-id "$k" >/dev/null 2>&1 || true; }; done \
                < <(_aws iam list-access-keys --user-name "$u" 2>/dev/null | jq -r '.AccessKeyMetadata[].AccessKeyId')
            _aws iam delete-user-policy --user-name "$u" --policy-name cipi-invoke >/dev/null 2>&1 || true
        fi
        if ! _aws iam get-user --user-name "$u" >/dev/null 2>&1 || _aws iam delete-user --user-name "$u" >/dev/null 2>&1; then
            _sls_cfg_update 'del(.invoke_user, .invoke_key_id)' || true
        else
            left+=("IAM user ${u}")
        fi
    fi
    rm -rf "$SLS_ETC" "$SLS_BIN"
    if [[ "$(jq -r '.nat // ""' <<< "$cfg")" == instance ]]; then
        _sls_nat_host_off "$(jq -r '.cidr // ""' <<< "$cfg")"
        _aws ec2 modify-instance-attribute --instance-id "$(jq -r .instance <<< "$cfg")" --source-dest-check >/dev/null 2>&1 || true
    fi
    _sls_nat_gateway_remove || left+=("NAT gateway")
    if [[ -n "$(jq -r '.bucket // empty' <<< "$cfg")" ]]; then
        _aws s3 rb "s3://$(jq -r .bucket <<< "$cfg")" --force >/dev/null 2>&1 && _sls_cfg_update 'del(.bucket)' || left+=("bucket $(jq -r .bucket <<< "$cfg")")
    fi
    # The server's own group comes off the instance before it can go.
    if [[ -n "$(jq -r '.sg_instance // empty' <<< "$cfg")" ]]; then
        local inst; inst=$(_sls_instance 2>/dev/null || echo '{}')
        if jq -e --arg s "$(jq -r .sg_instance <<< "$cfg")" '(.sgs // []) | index($s)' <<< "$inst" >/dev/null 2>&1; then
            # shellcheck disable=SC2046
            _aws ec2 modify-instance-attribute --instance-id "$(jq -r .instance <<< "$inst")" \
                --groups $(jq -r --arg s "$(jq -r .sg_instance <<< "$cfg")" '.sgs[] | select(. != $s)' <<< "$inst") >/dev/null 2>&1 || true
        fi
    fi
    [[ -n "$(jq -r '.rt_assoc // empty' <<< "$cfg")" ]] && { _aws ec2 disassociate-route-table --association-id "$(jq -r .rt_assoc <<< "$cfg")" >/dev/null 2>&1 || true; }
    [[ -n "$(jq -r '.route_table // empty' <<< "$cfg")" ]] && { _aws ec2 delete-route-table --route-table-id "$(jq -r .route_table <<< "$cfg")" >/dev/null 2>&1 && _sls_cfg_update 'del(.route_table, .rt_assoc)' || left+=("route table"); }
    # Lambda lets go of its network interfaces up to about 20 minutes after
    # the last function is deleted: until then the subnet and group stay.
    enis=$(_aws ec2 describe-network-interfaces --filters "Name=group-id,Values=$(jq -r '.sg_lambda // "none"' <<< "$cfg")" 2>/dev/null | jq -r '.NetworkInterfaces | length' || echo 0)
    if [[ "${enis:-0}" != 0 ]]; then
        left+=("subnet and security groups (Lambda still holds ${enis} network interface(s))")
    else
        [[ -n "$(jq -r '.subnet // empty' <<< "$cfg")" ]] && { _aws ec2 delete-subnet --subnet-id "$(jq -r .subnet <<< "$cfg")" >/dev/null 2>&1 && _sls_cfg_update 'del(.subnet, .cidr)' || left+=("subnet"); }
        local g
        for g in sg_instance sg_lambda; do
            [[ -n "$(jq -r --arg g "$g" '.[$g] // empty' <<< "$cfg")" ]] || continue
            _aws ec2 delete-security-group --group-id "$(jq -r --arg g "$g" '.[$g]' <<< "$cfg")" >/dev/null 2>&1 && _sls_cfg_update "del(.${g})" || left+=("security group $(jq -r --arg g "$g" '.[$g]' <<< "$cfg")")
        done
    fi
    if (( ${#left[@]} > 0 )); then
        _sls_cfg_update 'del(.ports) | .uninstall_pending = true' || true
        warn "Still on AWS: ${left[*]} — run sudo cipi serverless uninstall again in 20–30 minutes"
        log_action "SERVERLESS UNINSTALL (partial): ${left[*]}"
        return 1
    fi
    rm -f "${CIPI_CONFIG}/${SLS_CFG}"
    if declare -F _awsd_net_exists >/dev/null 2>&1 && _awsd_net_exists; then _awsd_sg_sync || true; fi
    id "$SLS_USER" &>/dev/null && userdel "$SLS_USER" >/dev/null 2>&1 || true
    log_action "SERVERLESS UNINSTALL"
    success "Lambda removed from this server (the policies in IAM are yours to keep or delete)"
}

# ── cipi.yml (called by lib/yml.sh) ──────────────────────────

# Plan the serverless: section. Without the key nothing changes;
# `serverless: false` turns Lambda off. Actions:
#   "serverless|enable:<base64 of the settings>|…", "serverless|disable:|…".
_sls_yml_plan() {   # <app> <serverless json>
    local app="$1" want="$2" cur cmp_cur cmp_want
    cur=$(_sls_state "$app")
    if [[ "$(jq -r '.disabled // false' <<< "$want")" == true ]]; then
        if [[ -n "$(jq -r '.mode // empty' <<< "$cur")" ]]; then
            if [[ "$(jq -r '.primary.live // false' <<< "$cur")" == true ]]; then
                _YML_BLOCKERS+=("serverless: false — '${app}' is cut over to CloudFront: sudo cipi serverless failback ${app} first")
            else
                _YML_ACTIONS+=("serverless|disable:|Lambda: off (functions, parameters and routes removed; the app stays on this server)")
            fi
        fi
        return 0
    fi
    if ! _aws_installed; then
        _YML_BLOCKERS+=("serverless: is declared, but AWS is not set up on this server — run: sudo cipi aws install")
        return 0
    fi
    if [[ "$(app_kind "$app")" != laravel ]]; then
        _YML_BLOCKERS+=("serverless: is declared, but '${app}' is a $(app_kind "$app") app — Lambda (Bref) is for Laravel apps")
        return 0
    fi
    if [[ "$(jq -r '.primary.live // false' <<< "$cur")" == true && "$(jq -r .mode <<< "$want")" != primary ]]; then
        _YML_BLOCKERS+=("serverless.mode: '${app}' is cut over to CloudFront — sudo cipi serverless failback ${app} first")
        return 0
    fi
    cmp_cur=$(jq -cS '{mode, memory, timeout, concurrency, routes: (.routes // [] | sort),
        primary: (if .mode == "primary" then {assets: (.primary.assets // [] | sort), routes_vps: (.primary.routes_vps // [] | sort), origin: (.primary.origin // null)} else null end)}' <<< "$cur")
    cmp_want=$(jq -cS --argjson c "$cur" '{mode, memory: (.web.memory // 1024), timeout: (.web.timeout // (if .mode == "primary" then 28 else 30 end)),
        concurrency: (.web.concurrency // 10), routes: (if .mode == "offload" then (.offload.routes // [] | sort) else [] end),
        primary: (if .mode == "primary" then {assets: (.primary.assets // [] | sort), routes_vps: (.primary.routes_vps // [] | sort),
          origin: (.primary.origin // $c.primary.origin // null)} else null end)}' <<< "$want")
    [[ -n "$(jq -r '.mode // empty' <<< "$cur")" && "$cmp_cur" == "$cmp_want" ]] && return 0
    _YML_ACTIONS+=("serverless|enable:$(printf '%s' "$cmp_want" | base64 -w0)|Lambda: $(jq -r '.mode' <<< "$cmp_want")$([[ -z "$(jq -r '.mode // empty' <<< "$cur")" ]] && echo " (on)" || echo " (settings)")$(jq -r 'if .mode == "offload" then ", routes " + (.routes | join(", ")) else "" end' <<< "$cmp_want"), $(jq -r .memory <<< "$cmp_want") MB, $(jq -r .timeout <<< "$cmp_want") s, concurrency $(jq -r .concurrency <<< "$cmp_want")")
    return 0
}

_sls_yml_apply() {   # <app> <enable:b64|disable:>
    local app="$1" op="${2%%:*}" arg="${2#*:}" w
    case "$op" in
        enable)
            w=$(printf '%s' "$arg" | base64 -d) || return 1
            local args=(--mode="$(jq -r .mode <<< "$w")" --memory="$(jq -r .memory <<< "$w")" --timeout="$(jq -r .timeout <<< "$w")" --concurrency="$(jq -r .concurrency <<< "$w")")
            if [[ "$(jq -r .mode <<< "$w")" == offload ]]; then
                args+=(--routes="$(jq -r '.routes | join(",")' <<< "$w")")
            else
                [[ "$(jq '.primary.assets | length' <<< "$w")" -gt 0 ]] && args+=(--assets="$(jq -r '.primary.assets | join(",")' <<< "$w")")
                args+=(--routes-vps="$(jq -r '.primary.routes_vps | if length == 0 then "none" else join(",") end' <<< "$w")")
                [[ -n "$(jq -r '.primary.origin // empty' <<< "$w")" ]] && args+=(--origin="$(jq -r .primary.origin <<< "$w")")
            fi
            _sls_enable "$app" "${args[@]}" ;;
        disable) _sls_disable "$app" ;;
        *) error "Unknown serverless action ${op}"; return 1 ;;
    esac
}

# ── Entry point ──────────────────────────────────────────────

serverless_command() {
    local sub="${1:-status}"
    [[ $# -gt 0 ]] && shift
    case "$sub" in
        setup)     _sls_setup "$@" ;;
        uninstall) _sls_uninstall "$@" ;;
        enable)    _sls_enable "$@" ;;
        disable)   _sls_disable "$@" ;;
        deploy)
            local app="${1:-}"; shift || true
            [[ -n "$app" && "$app" != --* ]] || { error "Usage: sudo cipi serverless deploy <app> [--force]"; exit 1; }
            _sls_need_enabled "$app"
            _sls_deploy "$app" "$@" || exit 1 ;;
        status)    _sls_status "$@" ;;
        doctor)    _sls_doctor "$@" ;;
        env)       _sls_env_cmd "$@" ;;
        logs)      _sls_logs "$@" ;;
        run)       _sls_run_cmd "$@" ;;
        cutover)   _sls_cutover "$@" ;;
        failback)  _sls_failback "$@" ;;
        eject)     _sls_eject "$@" ;;
        *) error "Unknown command: cipi serverless ${sub} — sudo cipi help serverless"; exit 1 ;;
    esac
}
