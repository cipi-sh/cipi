#!/bin/bash
#############################################
# Cipi — AWS: RDS (database), ElastiCache (Valkey) and SQS (queues) for an app
#
#   cipi aws database <app> on [--dedicated] [--class=db.t4g.micro] [--storage=20]
#                              [--no-copy|--replace] [--force] [--no-wait] [--engine=mariadb|pgsql]
#   cipi aws database <app> off --yes          back to the database it had
#   cipi aws database <app> [status] [--json]
#   cipi aws database <app> destroy --confirm=<app>
#   cipi aws cache <app> on [--dedicated] [--class=cache.t4g.micro] [--sessions|--no-sessions] [--no-wait]
#   cipi aws cache <app> off
#   cipi aws cache <app> [status] [--json]
#   cipi aws cache <app> destroy --confirm=<app>
#   cipi aws queues <app> on --names=default,pdf
#   cipi aws queues <app> off
#   cipi aws queues <app> [status] [--json]
#   cipi aws queues <app> destroy --confirm=<app>
#   cipi aws instances [--json]                the RDS and ElastiCache instances of this server
#   cipi aws instances destroy <id> --confirm=<id>
#
# And from cipi.yml (lib/yml.sh): aws.database, aws.cache, aws.queues.
#
# How it is built:
#   - One RDS instance and one ElastiCache instance per server are shared by
#     the apps that ask for them — a database and a user of each app's own on
#     RDS, a Valkey user of each app's own that reaches only its keys on
#     ElastiCache — as MariaDB and Valkey are shared on the server today.
#     --dedicated gives an app an instance of its own.
#   - The engine is the server's: the app's MariaDB (or MySQL) goes to RDS for
#     MariaDB (or MySQL), its PostgreSQL to RDS for PostgreSQL, the same major
#     version, so the copy is a dump and a restore. On a server without a
#     database server (lib/app-db.sh) there is nothing to copy: the app starts
#     with an empty database on RDS, MariaDB unless --engine= says otherwise,
#     of the version of the client that is here, which makes its dumps.
#   - Everything lives in the server's VPC, in two private subnets of its own
#     (RDS and ElastiCache ask for two zones), with a route table that has no
#     way out and a security group that lets in this server and its Lambda
#     functions only. Nothing has a public address.
#   - Passwords are Cipi's: the masters' in the vault (aws-data.json, root
#     only), each app's in its .env and in apps.json, never in cipi.yml.
#   - SQS queues are <queue>-cipi-<app>, each with a dead-letter queue; the
#     app's IAM user (lib/aws.sh) may use its own queues only.
#   - Data is never deleted by `off` or by editing cipi.yml. `destroy` and
#     `instances destroy` are the server's shell only, need --confirm, and
#     keep a last copy: a dump of the app's database, a final snapshot of an
#     RDS instance.
#############################################

[[ -z "${AWSD_CFG:-}" ]]     && readonly AWSD_CFG="aws-data.json"
[[ -z "${AWSD_CA_FILE:-}" ]] && readonly AWSD_CA_FILE="/usr/local/share/cipi/rds-ca.pem"
[[ -z "${AWSD_CA_URL:-}" ]]  && readonly AWSD_CA_URL="https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem"
[[ -z "${AWSD_DUMPS:-}" ]]   && readonly AWSD_DUMPS="/var/backups/cipi-aws"
[[ -z "${AWSD_SUPERVISOR:-}" ]] && readonly AWSD_SUPERVISOR="/etc/supervisor/conf.d"
AWSD_WAIT="${AWSD_WAIT:-2700}"    # seconds a new instance may take
AWSD_POLL="${AWSD_POLL:-20}"
[[ -z "${AWSD_MASTER:-}" ]]  && readonly AWSD_MASTER="cipiadmin"

# ── Small checks ─────────────────────────────────────────────

_awsd_db_class_ok()    { [[ "${1:-}" =~ ^db\.[a-z0-9]+\.[a-z0-9]+$ && ${#1} -le 40 ]]; }
_awsd_cache_class_ok() { [[ "${1:-}" =~ ^cache\.[a-z0-9]+\.[a-z0-9]+$ && ${#1} -le 40 ]]; }
_awsd_queue_ok()       { [[ "${1:-}" =~ ^[a-z0-9][a-z0-9_-]{0,35}$ ]]; }
_awsd_id_ok()          { [[ "${1:-}" =~ ^cipi-[a-z0-9]([a-z0-9-]{0,34}[a-z0-9])?$ && "$1" != *--* ]]; }
_awsd_pw()             { openssl rand -hex 24; }

# ── Server configuration (vault: aws-data.json) ──────────────
#   net        {vpc, instance, ip, subnets {zone: id}, cidrs {zone: cidr},
#               route_table, assocs {subnet: association}, sg}
#   instances  {<id>: {kind: database|cache, engine, version, class, shared,
#               app, port, endpoint, status, master_password (database),
#               user_group, default_user (cache), created_at}}

_awsd_cfg() { vault_read "$AWSD_CFG" 2>/dev/null || echo '{}'; }
_awsd_cfg_update() {   # <jq filter> [jq args…]
    local f="$1"; shift
    _awsd_cfg | jq "$@" "$f" | vault_write "$AWSD_CFG"
}
_awsd_inst() { _awsd_cfg | jq -c --arg i "$1" '.instances[$i] // empty'; }
_awsd_sid() {   # this instance's id without i-, for names
    local i; i=$(_aws_cfg | jq -r '.instance // empty'); i="${i#i-}"
    printf '%s' "${i:0:17}"
}
_awsd_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

_awsd_libs() {
    _aws_libs
    # shellcheck source=/dev/null
    declare -f _sls_instance >/dev/null 2>&1 || source "${CIPI_LIB}/serverless.sh"
    # shellcheck source=/dev/null
    declare -f db_dump_database >/dev/null 2>&1 || source "${CIPI_LIB}/db.sh"
    # shellcheck source=/dev/null
    declare -f app_db_json >/dev/null 2>&1 || source "${CIPI_LIB}/app-db.sh"
}

# aws … — like _aws_run, with what to do when the role may not do it.
_awsd_run() {   # <what> <aws args…>
    local what="$1"; shift
    local out errf rc=0
    errf=$(mktemp) || return 1
    out=$(_aws "$@" 2>"$errf") || rc=$?
    if (( rc != 0 )); then
        error "${what}: $(tr '\n' ' ' < "$errf" | sed -e 's/  */ /g' -e 's/^ //' | cut -c1-500)"
        if grep -qE 'AccessDenied|UnauthorizedOperation|not authorized' "$errf"; then
            echo -e "  ${DIM}The server's role may not do it yet: attach ${AWS_ROLE_NAME}-data (and update ${AWS_BOUNDARY}) — sudo cipi aws policy${NC}" >&2
        fi
        rm -f "$errf"
        return 1
    fi
    rm -f "$errf"
    printf '%s' "$out"
}

_awsd_tags() {   # [<app>] — Key=…,Value=… for --tags
    printf '%s\n' "Key=cipi:server,Value=$(_sls_instance_id)" "Key=cipi:host,Value=$(hostname)"
    [[ -z "${1:-}" ]] || printf '%s\n' "Key=cipi:app,Value=${1}"
}

# The boundary the account owner created has the statements of a Sid prefix.
_awsd_boundary_has() {   # <Sid> <what it is for>
    local acct arn ver doc
    acct=$(_aws_account); arn=$(_aws_boundary_arn "$acct")
    ver=$(_aws iam get-policy --policy-arn "$arn" 2>/dev/null | jq -r '.Policy.DefaultVersionId // empty')
    [[ -n "$ver" ]] || { error "The policy ${AWS_BOUNDARY} cannot be read — sudo cipi aws policy shows the policies"; return 1; }
    doc=$(_awsd_run "Read the policy ${AWS_BOUNDARY}" iam get-policy-version --policy-arn "$arn" --version-id "$ver") || return 1
    if jq -e --arg s "$1" '(.PolicyVersion.Document | if type == "string" then fromjson else . end)
            | any((.Statement // [])[]; (.Sid // "") == $s)' <<< "$doc" >/dev/null 2>&1; then
        return 0
    fi
    error "The policy ${AWS_BOUNDARY} has no ${1} statement yet (${2}) — sudo cipi aws policy prints it: IAM → Policies → ${AWS_BOUNDARY} → Edit → JSON"
    return 1
}

# ── Which app ────────────────────────────────────────────────

# laravel | symfony | wordpress — the apps whose database, cache or queues
# Cipi knows how to point elsewhere. 1 otherwise.
_awsd_kind() {   # <app>
    case "$(app_kind "$1")" in
        laravel)   echo laravel ;;
        symfony)   echo symfony ;;
        wordpress) echo wordpress ;;
        *) return 1 ;;
    esac
}

_awsd_need_app() {   # <app> <database|cache|queues>
    local app="${1:-}" what="$2" k
    _aws_app_ok "$app" && app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    _awsd_libs
    k=$(_awsd_kind "$app") || {
        error "'${app}' is a $(app_kind "$app") app — RDS, ElastiCache and SQS are wired into Laravel, Symfony and WordPress apps"
        exit 1
    }
    if [[ "$k" == wordpress && "$what" != database ]]; then
        error "'${app}' is a WordPress app: ElastiCache and SQS are wired into Laravel and Symfony apps (WordPress keeps the object cache on the server)"
        exit 1
    fi
    [[ -n "$(_awsd_sid)" ]] || { error "No instance id: run sudo cipi aws install again"; exit 1; }
}

_awsd_rel() { if [[ -d "/home/${1}/current" ]]; then echo "/home/${1}/current"; else echo "/home/${1}/htdocs"; fi; }

# The major version of laravel/framework in the release, or nothing.
_awsd_laravel_major() {   # <app>
    local lock; lock="$(_awsd_rel "$1")/composer.lock"
    [[ -f "$lock" ]] || return 0
    jq -r '[(.packages // [])[] | select(.name == "laravel/framework") | .version][0] // empty' "$lock" 2>/dev/null \
        | sed -E 's/^v//; s/\..*//'
}

# ── The network: two private subnets, a route table, a security group ──

_awsd_net_exists() { [[ -n "$(_awsd_cfg | jq -r '.net.sg // empty')" ]]; }

_awsd_net_ensure() {
    local inst vpc id az net other vpcs used z sub cidr out rt sg name assoc
    inst=$(_sls_instance) || return 1
    vpc=$(jq -r .vpc <<< "$inst"); id=$(jq -r .instance <<< "$inst"); az=$(jq -r .az <<< "$inst")
    net=$(_awsd_cfg | jq -c '.net // {}')
    if [[ -n "$(jq -r '.vpc // empty' <<< "$net")" && "$(jq -r '.vpc' <<< "$net")" != "$vpc" ]]; then
        error "The data subnets are in $(jq -r .vpc <<< "$net"), this instance is in ${vpc}"
        return 1
    fi

    # This server's zone, and one more: RDS and ElastiCache ask for two.
    other=$(jq -r --arg z "$az" '(.subnets // {}) | keys[] | select(. != $z)' <<< "$net" | head -n1)
    if [[ -z "$other" ]]; then
        other=$(_awsd_run "Read the availability zones" ec2 describe-availability-zones --filters Name=state,Values=available \
            | jq -r --arg z "$az" '[.AvailabilityZones[] | select((.ZoneType // "availability-zone") == "availability-zone")
                                    | .ZoneName | select(. != $z)] | sort | .[0] // empty') || return 1
        [[ -n "$other" ]] || { error "RDS and ElastiCache need two availability zones: this region has only ${az}"; return 1; }
    fi
    vpcs=$(_awsd_run "Read the VPC" ec2 describe-vpcs --vpc-ids "$vpc" \
        | jq -r '[(.Vpcs[0].CidrBlockAssociationSet // [])[] | select(.CidrBlockState.State == "associated") | .CidrBlock] | join(",")') || return 1
    used=$(_awsd_run "Read the subnets" ec2 describe-subnets --filters "Name=vpc-id,Values=${vpc}" \
        | jq -r '[.Subnets[].CidrBlock] | join(",")') || return 1
    for z in "$az" "$other"; do
        sub=$(jq -r --arg z "$z" '(.subnets // {})[$z] // empty' <<< "$net")
        [[ -z "$sub" ]] || continue
        step "Private subnet for the data services (${z})..."
        cidr=$(_sls_py cidr "$vpcs" "$used" 27) || { error "No free /27 left in the VPC (${vpcs}) for the data services"; return 1; }
        out=$(_awsd_run "Create the subnet" ec2 create-subnet --vpc-id "$vpc" --cidr-block "$cidr" --availability-zone "$z" \
            --tag-specifications "$(_sls_tagspec subnet "cipi-data-${id}-${z}")") || return 1
        sub=$(jq -r '.Subnet.SubnetId' <<< "$out")
        used="${used:+${used},}${cidr}"
        _awsd_cfg_update '.net.subnets[$z] = $s | .net.cidrs[$z] = $c | .net.vpc = $v | .net.instance = $i' \
            --arg z "$z" --arg s "$sub" --arg c "$cidr" --arg v "$vpc" --arg i "$id" || return 1
        net=$(_awsd_cfg | jq -c '.net')
    done

    # Their own route table: the VPC's local route and nothing else.
    rt=$(jq -r '.route_table // empty' <<< "$net")
    if [[ -z "$rt" ]]; then
        out=$(_awsd_run "Create the route table" ec2 create-route-table --vpc-id "$vpc" \
            --tag-specifications "$(_sls_tagspec route-table "cipi-data-${id}")") || return 1
        rt=$(jq -r '.RouteTable.RouteTableId' <<< "$out")
        _awsd_cfg_update '.net.route_table = $r' --arg r "$rt" || return 1
        net=$(_awsd_cfg | jq -c '.net')
    fi
    while IFS= read -r sub; do
        [[ -n "$sub" ]] || continue
        [[ -z "$(jq -r --arg s "$sub" '(.assocs // {})[$s] // empty' <<< "$net")" ]] || continue
        assoc=$(_awsd_run "Associate the route table" ec2 associate-route-table --route-table-id "$rt" --subnet-id "$sub" \
            | jq -r '.AssociationId') || return 1
        _awsd_cfg_update '.net.assocs[$s] = $a' --arg s "$sub" --arg a "$assoc" || return 1
    done < <(jq -r '(.subnets // {})[]' <<< "$net")

    # The security group: this server and its Lambda functions, on the ports
    # of what runs there (_awsd_sg_sync).
    sg=$(jq -r '.sg // empty' <<< "$net"); name="cipi-data-${id}"
    [[ -n "$sg" ]] || sg=$(_sls_sg_find "$vpc" "$name")
    if [[ -z "$sg" ]]; then
        step "Security group for the data services..."
        out=$(_awsd_run "Create the security group" ec2 create-security-group --group-name "$name" \
            --description "Cipi: RDS and ElastiCache of ${id}" --vpc-id "$vpc" \
            --tag-specifications "$(_sls_tagspec security-group "$name")") || return 1
        sg=$(jq -r '.GroupId' <<< "$out")
    fi
    _awsd_cfg_update '.net.sg = $g | .net.ip = $ip | .net.vpc = $v | .net.instance = $i' \
        --arg g "$sg" --arg ip "$(jq -r .ip <<< "$inst")" --arg v "$vpc" --arg i "$id" || return 1
    _awsd_sg_sync
}

# The group lets in, on each port in use, this server and the subnet of its
# Lambda functions (when there is one) — and nothing else.
_awsd_sg_sync() {
    local cfg sg ip lam want cur p c
    cfg=$(_awsd_cfg); sg=$(jq -r '.net.sg // empty' <<< "$cfg")
    [[ -n "$sg" ]] || return 0
    ip=$(jq -r '.net.ip // empty' <<< "$cfg")
    lam=""
    declare -F _sls_cfg >/dev/null 2>&1 && lam=$(_sls_cfg | jq -r '.cidr // empty')
    want=$(jq -c --arg ip "$ip" --arg l "$lam" '
        [(.instances // {})[] | .port] | unique as $ports
        | [$ports[] as $p | (["\($ip)/32"] + (if $l == "" then [] else [$l] end))[] as $c | {p: $p, c: $c}]' <<< "$cfg")
    cur=$(_awsd_run "Read the security group" ec2 describe-security-groups --group-ids "$sg" \
        | jq -c '[.SecurityGroups[0].IpPermissions[]? | select(.IpProtocol == "tcp" and .FromPort == .ToPort)
                  | .FromPort as $p | (.IpRanges // [])[] | {p: $p, c: .CidrIp}]') || return 1
    while IFS=$'\t' read -r p c; do
        [[ -n "$p" ]] || continue
        _awsd_run "Open port ${p} to ${c}" ec2 authorize-security-group-ingress --group-id "$sg" --ip-permissions \
            "$(jq -nc --argjson p "$p" --arg c "$c" '[{IpProtocol: "tcp", FromPort: $p, ToPort: $p, IpRanges: [{CidrIp: $c, Description: "Cipi"}]}]')" >/dev/null || return 1
    done < <(jq -r --argjson cur "$cur" '(. - $cur)[] | [.p, .c] | @tsv' <<< "$want")
    while IFS=$'\t' read -r p c; do
        [[ -n "$p" ]] || continue
        _awsd_run "Close port ${p} to ${c}" ec2 revoke-security-group-ingress --group-id "$sg" --ip-permissions \
            "$(jq -nc --argjson p "$p" --arg c "$c" '[{IpProtocol: "tcp", FromPort: $p, ToPort: $p, IpRanges: [{CidrIp: $c}]}]')" >/dev/null || return 1
    done < <(jq -r --argjson want "$want" '(. - $want)[] | [.p, .c] | @tsv' <<< "$cur")
    return 0
}

# What is left of the network once no instance is: subnet groups, the group,
# the route table, the subnets. Only what Cipi created.
_awsd_net_teardown() {
    local net sid sub a
    net=$(_awsd_cfg | jq -c '.net // {}'); sid=$(_awsd_sid)
    [[ "$(jq -r '.vpc // empty' <<< "$net")" != "" ]] || return 0
    _aws rds delete-db-subnet-group --db-subnet-group-name "cipi-${sid}" >/dev/null 2>&1 || true
    _aws elasticache delete-cache-subnet-group --cache-subnet-group-name "cipi-${sid}" >/dev/null 2>&1 || true
    while IFS=$'\t' read -r sub a; do
        [[ -n "$a" ]] && _aws ec2 disassociate-route-table --association-id "$a" >/dev/null 2>&1 || true
    done < <(jq -r '(.assocs // {}) | to_entries[] | [.key, .value] | @tsv' <<< "$net")
    [[ -z "$(jq -r '.route_table // empty' <<< "$net")" ]] || _aws ec2 delete-route-table --route-table-id "$(jq -r .route_table <<< "$net")" >/dev/null 2>&1 || true
    [[ -z "$(jq -r '.sg // empty' <<< "$net")" ]] || _awsd_run "Delete the security group" ec2 delete-security-group --group-id "$(jq -r .sg <<< "$net")" >/dev/null || return 1
    while IFS= read -r sub; do
        [[ -n "$sub" ]] && { _awsd_run "Delete the subnet ${sub}" ec2 delete-subnet --subnet-id "$sub" >/dev/null || return 1; }
    done < <(jq -r '(.subnets // {})[]' <<< "$net")
    _awsd_cfg_update 'del(.net)'
}

# ── Instances ────────────────────────────────────────────────

# shared: one per server (and engine family); dedicated: one per app.
_awsd_id_for() {   # <database|cache> <app> <dedicated true|false> <engine>
    local kind="$1" app="$2" ded="$3" eng="$4" sid; sid=$(_awsd_sid)
    if [[ "$ded" == true ]]; then
        printf 'cipi-%s-%s' "${app:0:26}" "$(openssl rand -hex 2)"
    elif [[ "$kind" == cache ]]; then
        printf 'cipi-%s-cache' "$sid"
    elif [[ "$eng" == postgres ]]; then
        printf 'cipi-%s-pg' "$sid"
    else
        printf 'cipi-%s-db' "$sid"
    fi
}

# Who uses an instance: the apps whose database or cache is on it.
_awsd_users_of() {   # <id>
    vault_read apps.json | jq -r --arg i "$1" 'to_entries[]
        | select((.value.aws.database.instance // "") == $i or (.value.aws.cache.instance // "") == $i) | .key'
}

# Polls until the command fails: what it reads is gone. 1 after ~90 tries.
_awsd_gone() {   # <command…>
    local n=0
    while "$@" >/dev/null 2>&1; do
        n=$((n + 1)); (( n > 90 )) && return 1
        sleep "$AWSD_POLL"
    done
    return 0
}

_awsd_wait() {   # <what> <seconds> <command that prints the status> — 0 when "available"
    local what="$1" max="$2"; shift 2
    local waited=0 s=""
    while true; do
        s=$("$@" 2>/dev/null || true)
        [[ "$s" == available ]] && return 0
        case "$s" in
            failed|deleting|incompatible-*|storage-full|create-failed|inaccessible-encryption-credentials*)
                error "${what} is ${s} — sudo cipi aws instances"; return 1 ;;
        esac
        if (( waited >= max )); then
            warn "${what} is still ${s:-being created} — run the same command again in a few minutes"
            return 2
        fi
        (( waited == 0 )) && step "Waiting for ${what} (${s:-creating}) — RDS and ElastiCache take 5 to 15 minutes..."
        sleep "$AWSD_POLL"
        waited=$(( waited + (AWSD_POLL > 0 ? AWSD_POLL : 1) ))
    done
}

# ── RDS ──────────────────────────────────────────────────────

# mariadb | mysql | postgres for the app's database on this server, and its
# version: what RDS must run for a dump to restore as it is.
_awsd_db_engine() {   # <app> [engine asked for] → "<rds engine>\t<local engine>"
    local app="$1" e="${2:-}"
    [[ -n "$e" ]] || e=$(db_lookup_engine_for_name "$app" 2>/dev/null) || e=$(db_get_default_engine 2>/dev/null || echo mariadb)
    case "$e" in
        pgsql) printf 'postgres\tpgsql\n' ;;
        *) if [[ "$(db_mysql_flavor)" == mysql ]]; then printf 'mysql\tmariadb\n'; else printf 'mariadb\tmariadb\n'; fi ;;
    esac
}

_awsd_local_version() {   # <local engine> → 11.4 | 8.0 | 16
    local v
    case "$1" in
        mariadb)
            v=$(db_mysql_as_root "$(db_get_root_password mariadb)" "$(db_mysql_client)" -N -B -e 'SELECT VERSION()' 2>/dev/null | head -n1)
            grep -oE '^[0-9]+\.[0-9]+' <<< "$v" ;;
        pgsql)
            v=$(PGPASSWORD="$(db_get_root_password pgsql)" psql -U postgres -h 127.0.0.1 -p 5432 -tAq -c 'SHOW server_version' 2>/dev/null | head -n1)
            grep -oE '^[0-9]+' <<< "$v" ;;
    esac
}

# The version of the client on this server, where there is no server to ask:
# it creates the app's database on RDS and dumps it, and pg_dump refuses a
# server newer than itself. "mariadb from 11.4.5-MariaDB, client 15.2",
# "mysql  Ver 8.4.3 for Linux", "pg_dump (PostgreSQL) 16.10".
_awsd_client_version() {   # <local engine> → 11.4 | 8.4 | 16
    case "$1" in
        mariadb) "$(db_mysql_client)" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 | cut -d. -f1,2 ;;
        pgsql)   { command -v psql >/dev/null 2>&1 && pg_dump --version 2>/dev/null; } | grep -oE '[0-9]+' | head -n1 ;;
    esac || true
}

# Where the data of the app is now, for `on`:
#   here       in the database with its name on this server: it is copied
#   sqlite     in its SQLite file, and there is something in it
#   external   in a database on another server
#   none       nowhere: a new app, or an .env that names a database which is not here
_awsd_db_source() {   # <app> <local engine>
    local app="$1" at f
    at=$(app_db_json "$app" | jq -r .at)
    if [[ -z "$(app_get "$app" db_at)" || "$at" == local ]] && db_engine_is_installed "$2" && db_database_exists "$2" "$app"; then
        echo here
    elif [[ "$at" == sqlite ]]; then
        f=$(app_db_sqlite_file "$app") && app_as "$app" test -s "$f" < /dev/null && { echo sqlite; return 0; }
        echo none
    elif [[ "$at" == external ]]; then echo external
    else echo none; fi
}

# The newest version RDS has of that major (and minor, for MariaDB/MySQL).
# "older": without one, the newest below it.
_awsd_rds_version() {   # <rds engine> <local version> [older]
    _awsd_run "Read the versions RDS has" rds describe-db-engine-versions --engine "$1" \
        | jq -r --arg m "$2" --arg o "${3:-}" 'def nums: split(".") | map(tonumber? // 0);
              ($m | nums) as $v
              | [.DBEngineVersions[].EngineVersion] | sort_by(nums)
              | (map(select(. == $m or startswith($m + "."))) | last)
                // (if $o == "older" then map(select((nums)[0:($v | length)] < $v)) | last else null end)
                // empty'
}

_awsd_ca_ensure() {
    [[ -s "$AWSD_CA_FILE" ]] && return 0
    step "Downloading the RDS certificate authorities..."
    mkdir -p "$(dirname "$AWSD_CA_FILE")"
    local tmp; tmp=$(mktemp) || return 1
    if ! curl -fsSL "$AWSD_CA_URL" -o "$tmp" || ! grep -q 'BEGIN CERTIFICATE' "$tmp"; then
        rm -f "$tmp"; error "Could not download ${AWSD_CA_URL}"; return 1
    fi
    install -m 0644 "$tmp" "$AWSD_CA_FILE"; rm -f "$tmp"
}

_awsd_db_status() { _aws rds describe-db-instances --db-instance-identifier "$1" | jq -r '.DBInstances[0].DBInstanceStatus // empty'; }

# The instance exists — created if not. 2 when it is not available yet and
# --no-wait (or the wait ran out).
_awsd_db_instance_ensure() {   # <id> <rds engine> <local version> <class> <storage> <shared> <app> <nowait> [older]
    local id="$1" eng="$2" lv="$3" class="$4" storage="$5" shared="$6" app="$7" nowait="$8" older="${9:-}"
    local cur ver pw sgrp out rc
    cur=$(_awsd_inst "$id")
    if [[ -z "$cur" ]] || ! _aws rds describe-db-instances --db-instance-identifier "$id" >/dev/null 2>&1; then
        if [[ -n "$cur" && "$(jq -r '.status // ""' <<< "$cur")" == available ]]; then
            error "The RDS instance ${id} is gone — sudo cipi aws instances"
            return 1
        fi
        ver=$(_awsd_rds_version "$eng" "$lv" "$older") || return 1
        if [[ -z "$ver" ]]; then
            if [[ "$older" == older ]]; then error "RDS has no ${eng} up to ${lv}, the version of the client on this server, in $(_aws_region)"
            else error "RDS has no ${eng} ${lv} in $(_aws_region) — the server runs ${lv}: the copy needs the same version"; fi
            return 1
        fi
        _awsd_net_ensure || return 1
        sgrp="cipi-$(_awsd_sid)"
        if ! _aws rds describe-db-subnet-groups --db-subnet-group-name "$sgrp" >/dev/null 2>&1; then
            # shellcheck disable=SC2046
            _awsd_run "Create the database subnet group" rds create-db-subnet-group --db-subnet-group-name "$sgrp" \
                --db-subnet-group-description "Cipi: the data subnets of $(_sls_instance_id)" \
                --subnet-ids $(_awsd_cfg | jq -r '.net.subnets[]') --tags $(_awsd_tags) >/dev/null || return 1
        fi
        pw=$(jq -r '.master_password // empty' <<< "$cur"); [[ -n "$pw" ]] || pw=$(_awsd_pw)
        # Saved first: a creation that times out on our side still has its password.
        _awsd_cfg_update '.instances[$i] = {kind: "database", engine: $e, version: $v, class: $c, storage: ($s | tonumber),
                shared: ($sh == "true"), app: (if $sh == "true" then null else $a end), port: (if $e == "postgres" then 5432 else 3306 end),
                endpoint: null, status: "creating", master_user: $mu, master_password: $pw, created_at: $t}' \
            --arg i "$id" --arg e "$eng" --arg v "$ver" --arg c "$class" --arg s "$storage" --arg sh "$shared" --arg a "$app" \
            --arg mu "$AWSD_MASTER" --arg pw "$pw" --arg t "$(_awsd_now)" || return 1
        _awsd_sg_sync || return 1
        step "Creating the RDS instance ${id} (${eng} ${ver}, ${class}, ${storage} GB)..."
        # shellcheck disable=SC2046
        out=$(_awsd_run "Create the RDS instance" rds create-db-instance --db-instance-identifier "$id" \
            --engine "$eng" --engine-version "$ver" --db-instance-class "$class" \
            --allocated-storage "$storage" --max-allocated-storage $(( storage * 5 )) --storage-type gp3 --storage-encrypted \
            --master-username "$AWSD_MASTER" --master-user-password "$pw" \
            --db-subnet-group-name "$sgrp" --vpc-security-group-ids "$(_awsd_cfg | jq -r '.net.sg')" \
            --no-publicly-accessible --backup-retention-period 7 --deletion-protection --copy-tags-to-snapshot \
            --auto-minor-version-upgrade --tags $(_awsd_tags "$([[ "$shared" == true ]] || echo "$app")")) || {
            _awsd_cfg_update 'del(.instances[$i])' --arg i "$id"; _awsd_sg_sync || true; return 1; }
        log_action "AWS RDS CREATE: ${id} ${eng} ${ver} ${class} shared=${shared}"
    fi
    if [[ "$nowait" == true && "$(_awsd_db_status "$id")" != available ]]; then
        return 2
    fi
    rc=0; _awsd_wait "the RDS instance ${id}" "$AWSD_WAIT" _awsd_db_status "$id" || rc=$?
    (( rc == 0 )) || return "$rc"
    out=$(_awsd_run "Read the RDS instance" rds describe-db-instances --db-instance-identifier "$id") || return 1
    _awsd_cfg_update '.instances[$i].endpoint = $h | .instances[$i].port = ($p | tonumber) | .instances[$i].status = "available"' \
        --arg i "$id" --arg h "$(jq -r '.DBInstances[0].Endpoint.Address' <<< "$out")" \
        --arg p "$(jq -r '.DBInstances[0].Endpoint.Port // 3306' <<< "$out")" || return 1
}

# SQL on an RDS instance — as its master, or as an app's user.
_awsd_sql() {   # <id> <database or ""> <sql> [user] [password]
    local id="$1" db="$2" sql="$3" i eng host port user pw
    i=$(_awsd_inst "$id"); eng=$(jq -r .engine <<< "$i"); host=$(jq -r .endpoint <<< "$i"); port=$(jq -r .port <<< "$i")
    user="${4:-$(jq -r .master_user <<< "$i")}"; pw="${5:-$(jq -r .master_password <<< "$i")}"
    if [[ "$eng" == postgres ]]; then
        PGPASSWORD="$pw" PGSSLMODE=verify-full PGSSLROOTCERT="$AWSD_CA_FILE" PGCONNECT_TIMEOUT=15 \
            psql -h "$host" -p "$port" -U "$user" -d "${db:-postgres}" -v ON_ERROR_STOP=1 -tAq -c "$sql"
    else
        # shellcheck disable=SC2046
        "$(db_mysql_client)" --defaults-extra-file=<(printf '[client]\nuser=%s\npassword="%s"\nhost=%s\nport=%s\nssl-ca=%s\nconnect-timeout=15\n' \
            "$user" "$pw" "$host" "$port" "$AWSD_CA_FILE") -N -B $([[ -n "$db" ]] && printf '%s' "$db") -e "$sql"
    fi
}

# The app's database and user on the instance — the same names as on the
# server, its own password. Idempotent.
_awsd_db_user_ensure() {   # <id> <name> <user> <password>
    local id="$1" n="$2" u="$3" pw="$4" eng
    eng=$(_awsd_inst "$id" | jq -r .engine)
    if [[ "$eng" == postgres ]]; then
        _awsd_sql "$id" "" "DO \$\$ BEGIN IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${u}') THEN CREATE ROLE \"${u}\" LOGIN PASSWORD '${pw}'; ELSE ALTER ROLE \"${u}\" LOGIN PASSWORD '${pw}'; END IF; END \$\$; GRANT \"${u}\" TO CURRENT_USER;" >/dev/null || return 1
        if [[ "$(_awsd_sql "$id" "" "SELECT 1 FROM pg_database WHERE datname = '${n}'")" != 1 ]]; then
            _awsd_sql "$id" "" "CREATE DATABASE \"${n}\" OWNER \"${u}\"" >/dev/null || return 1
        fi
    else
        _awsd_sql "$id" "" "CREATE DATABASE IF NOT EXISTS \`${n}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci; CREATE USER IF NOT EXISTS '${u}'@'%' IDENTIFIED BY '${pw}'; ALTER USER '${u}'@'%' IDENTIFIED BY '${pw}'; GRANT ALL PRIVILEGES ON \`${n}\`.* TO '${u}'@'%';" >/dev/null || return 1
    fi
}

_awsd_db_tables() {   # <id> <name> <user> <password> → how many tables the database has
    local eng; eng=$(_awsd_inst "$1" | jq -r .engine)
    if [[ "$eng" == postgres ]]; then
        _awsd_sql "$1" "$2" "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public'" "$3" "$4"
    else
        _awsd_sql "$1" "" "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '${2}'" "$3" "$4"
    fi
}

# DEFINER clauses name users RDS does not have (root@localhost): the objects
# get the app's user instead.
_awsd_strip_definers() { sed -E '/^INSERT INTO /!s/DEFINER=`[^`]*`@`[^`]*`//g'; }

# A dump restored into the app's database on RDS: this server's, when the
# database moves; a backup's (cipi backup restore, through db.sh). PostgreSQL
# gets an empty public schema first, in the same transaction, as on the
# server; MariaDB and MySQL dumps drop their tables themselves.
_awsd_db_restore() {   # <id> <dump> <name> <user> <password>
    local id="$1" f="$2" n="$3" u="$4" pw="$5" i host port
    i=$(_awsd_inst "$id"); host=$(jq -r .endpoint <<< "$i"); port=$(jq -r .port <<< "$i")
    if [[ "$(jq -r .engine <<< "$i")" == postgres ]]; then
        ( set -o pipefail
          { printf '%s\n' "BEGIN;" "DROP SCHEMA public CASCADE; CREATE SCHEMA public;"
            _db_dump_cat "$f" && printf '%s\n' "COMMIT;"
          } | PGPASSWORD="$pw" PGSSLMODE=verify-full PGSSLROOTCERT="$AWSD_CA_FILE" \
              psql -h "$host" -p "$port" -U "$u" -d "$n" -v ON_ERROR_STOP=1 -q >/dev/null )
    else
        ( set -o pipefail
          _db_dump_cat "$f" | _db_mysql_restore_filter "$( [[ "$(jq -r .engine <<< "$i")" == mysql ]] && echo mysql || echo mariadb)" \
              | _awsd_strip_definers \
              | "$(db_mysql_client)" --defaults-extra-file=<(printf '[client]\nuser=%s\npassword="%s"\nhost=%s\nport=%s\nssl-ca=%s\n' \
                    "$u" "$pw" "$host" "$port" "$AWSD_CA_FILE") "$n" )
    fi
}

# cipi backup restore of the database of an app that uses RDS: there.
_awsd_db_restore_app() {   # <app> <dump>
    local st; st=$(_aws_state "$1")
    _awsd_db_restore "$(jq -r .database.instance <<< "$st")" "$2" "$(jq -r .database.name <<< "$st")" \
        "$(jq -r .database.user <<< "$st")" "$(jq -r .database.password <<< "$st")"
}

# A dump of the app's database on RDS (backups, destroy). Tables matching the
# patterns (as the backup profile's exclude_tables) are left out.
_awsd_db_dump() {   # <app> <out.gz> [excludes]
    local app="$1" out="$2" excl="${3:-}" st id i host port n u pw t pat
    st=$(_aws_state "$app"); id=$(jq -r '.database.instance // empty' <<< "$st")
    i=$(_awsd_inst "$id"); [[ -n "$i" ]] || return 1
    host=$(jq -r .endpoint <<< "$i"); port=$(jq -r .port <<< "$i")
    n=$(jq -r .database.name <<< "$st"); u=$(jq -r .database.user <<< "$st"); pw=$(jq -r .database.password <<< "$st")
    local -a skip=()
    if [[ -n "$excl" ]]; then
        local tables
        if [[ "$(jq -r .engine <<< "$i")" == postgres ]]; then
            tables=$(_awsd_sql "$id" "$n" "SELECT table_name FROM information_schema.tables WHERE table_schema = 'public'" "$u" "$pw" 2>/dev/null || true)
        else
            tables=$(_awsd_sql "$id" "" "SELECT table_name FROM information_schema.tables WHERE table_schema = '${n}'" "$u" "$pw" 2>/dev/null || true)
        fi
        while IFS= read -r t; do
            [[ -n "$t" ]] || continue
            while IFS= read -r pat; do
                pat="${pat#"${pat%%[![:space:]]*}"}"; pat="${pat%"${pat##*[![:space:]]}"}"
                [[ -n "$pat" ]] || continue
                # shellcheck disable=SC2053
                [[ "$pat" == *.* ]] && { [[ "$n" == ${pat%%.*} ]] || continue; pat="${pat#*.}"; }
                # shellcheck disable=SC2053
                [[ "$t" == $pat ]] && skip+=("$t")
            done < <(tr ',' '\n' <<< "$excl")
        done <<< "$tables"
    fi
    if [[ "$(jq -r .engine <<< "$i")" == postgres ]]; then
        local -a ex=(); for t in "${skip[@]}"; do ex+=("--exclude-table=${t}"); done
        ( set -o pipefail
          PGPASSWORD="$pw" PGSSLMODE=verify-full PGSSLROOTCERT="$AWSD_CA_FILE" \
              pg_dump -h "$host" -p "$port" -U "$u" --no-owner --no-acl "${ex[@]}" "$n" | gzip > "$out" )
    else
        local -a ig=(); for t in "${skip[@]}"; do ig+=("--ignore-table=${n}.${t}"); done
        ( set -o pipefail
          mysqldump --defaults-extra-file=<(printf '[client]\nuser=%s\npassword="%s"\nhost=%s\nport=%s\nssl-ca=%s\n' \
                "$u" "$pw" "$host" "$port" "$AWSD_CA_FILE") --single-transaction --routines --triggers --no-tablespaces \
                "${ig[@]}" "$n" | gzip > "$out" )
    fi
    [[ -s "$out" ]]
}

# Maintenance while the data moves: Laravel's own. Other apps have none.
_awsd_down() {   # <app>
    local app="$1" php rel; php=$(app_get "$app" php); rel=$(_awsd_rel "$app")
    [[ "$(_awsd_kind "$app")" == laravel && -f "${rel}/artisan" && -n "$php" ]] || return 0
    step "Maintenance mode on ('${app}' answers 503 while its database moves)..."
    app_as "$app" "/usr/bin/php${php}" "${rel}/artisan" down --retry=60 >/dev/null 2>&1 || warn "php artisan down failed — the app stays up during the copy"
}
_awsd_up() {   # <app>
    local app="$1" php rel; php=$(app_get "$app" php); rel=$(_awsd_rel "$app")
    [[ "$(_awsd_kind "$app")" == laravel && -f "${rel}/artisan" && -n "$php" ]] || return 0
    app_as "$app" "/usr/bin/php${php}" "${rel}/artisan" up >/dev/null 2>&1 || warn "php artisan up failed — run it: the app is still in maintenance"
}

# The app reads its new settings now: Laravel's cached config, the workers,
# Octane and Reverb, and Lambda.
_awsd_refresh() {   # <app>
    local app="$1" php rel
    php=$(app_get "$app" php); rel=$(_awsd_rel "$app")
    if [[ "$(_awsd_kind "$app")" == laravel && -f "${rel}/bootstrap/cache/config.php" && -n "$php" ]]; then
        app_as "$app" "/usr/bin/php${php}" "${rel}/artisan" config:cache >/dev/null 2>&1 \
            || warn "php artisan config:cache failed in ${rel} — run it, or deploy: the app still reads its old settings"
    fi
    if [[ -x /usr/local/bin/cipi-worker ]]; then /usr/local/bin/cipi-worker restart "$app" >/dev/null 2>&1 || true; fi
    if declare -F _sls_enabled >/dev/null 2>&1 && _sls_enabled "$app"; then
        step "Lambda gets the new settings..."
        ( _sls_env_cmd sync "$app" ) >/dev/null 2>&1 || warn "Lambda still has the old settings: sudo cipi serverless env sync ${app}"
    fi
    return 0
}

# What `off` goes back to, in words.
_awsd_db_before() {   # <here|sqlite|external|none|"">
    case "$1" in
        sqlite)   echo "its SQLite database" ;;
        external) echo "the database it had on another server" ;;
        none)     echo "the .env it had, without a database that works" ;;
        *)        echo "the database on this server" ;;
    esac
}

_awsd_db_on() {   # <app> [--dedicated] [--class=] [--storage=] [--no-copy|--replace] [--force] [--no-wait] [--engine=]
    local app="$1"; shift
    unset ARG_dedicated ARG_class ARG_storage ARG_no_copy ARG_replace ARG_force ARG_no_wait ARG_engine 2>/dev/null || true
    parse_args "$@"
    _aws_need_installed; _awsd_need_app "$app" database
    local st cur ded class storage nowait copy=true replace="${ARG_replace:-false}" force="${ARG_force:-false}"
    local eng leng lv id kind n u pw rc tables tmp shared down=false asked="" from older="" was_at
    st=$(_aws_state "$app"); cur=$(jq -c '.database // {}' <<< "$st")
    kind=$(_awsd_kind "$app")
    [[ "${ARG_no_copy:-false}" == true ]] && copy=false
    nowait="${ARG_no_wait:-false}"
    if [[ "$(jq -r '.attached // false' <<< "$cur")" == true ]]; then
        _aws_wire "$app" true || exit 1
        success "'${app}' already uses its database on RDS ($(jq -r .instance <<< "$cur"))"
        return 0
    fi
    if [[ -n "${ARG_engine:-}" ]]; then
        asked=$(db_normalize_engine "$ARG_engine") || { error "Invalid engine. Use: mariadb or pgsql"; exit 1; }
    fi
    id=$(jq -r '.instance // empty' <<< "$cur")
    if [[ -n "$id" ]]; then
        # On RDS before: what it is there is what it stays.
        [[ -n "$asked" ]] || asked=$([[ "$(jq -r '.engine // ""' <<< "$cur")" == postgres ]] && echo pgsql || echo mariadb)
    fi
    IFS=$'\t' read -r eng leng < <(_awsd_db_engine "$app" "$asked")
    if [[ "$kind" == wordpress && "$leng" != mariadb ]]; then
        error "WordPress runs on MySQL or MariaDB only"; exit 1
    fi
    if [[ -n "$id" ]]; then
        if [[ "$(jq -r '.engine // ""' <<< "$cur")" != "$eng" ]]; then
            error "'${app}' has a $(jq -r .engine <<< "$cur") database on ${id} — sudo cipi aws database ${app} destroy --confirm=${app} first to change it"
            exit 1
        fi
        ded=$([[ "$(_awsd_inst "$id" | jq -r 'if .shared == false then false else true end')" == false ]] && echo true || echo false)
        if [[ -n "${ARG_dedicated:-}" && "${ARG_dedicated}" != "$ded" ]]; then
            error "'${app}' has its database on ${id} — sudo cipi aws database ${app} destroy --confirm=${app} first to move it"
            exit 1
        fi
    else
        ded="${ARG_dedicated:-false}"
    fi
    class="${ARG_class:-db.t4g.micro}"
    storage="${ARG_storage:-20}"
    _awsd_db_class_ok "$class" || { error "Invalid instance class '${class}' — like db.t4g.micro, db.t4g.small, db.m7g.large"; exit 1; }
    [[ "$storage" =~ ^[0-9]+$ ]] && (( storage >= 20 && storage <= 6000 )) || { error "--storage is in GB, 20 to 6000"; exit 1; }

    # The data that moves: the app's database on this server. One in SQLite or
    # on another server is not turned into a dump for RDS: said, never left
    # behind in silence.
    from=$(_awsd_db_source "$app" "$leng")
    if [[ "$copy" == true ]]; then
        case "$from" in
            sqlite)
                error "'${app}' has its data in $(app_db_words "$app"), which is not copied to RDS: --no-copy starts with an empty database there, and the file stays as it is"
                exit 1 ;;
            external)
                error "The data of '${app}' is not on this server: $(app_db_words "$app"). --no-copy starts with an empty database on RDS; the copy from there is yours to make (mysqldump, pg_dump)"
                exit 1 ;;
            none)
                if db_engine_is_installed "$leng"; then
                    error "'${app}' has no database named ${app} on this server ($(db_engine_label "$leng")) to copy — --no-copy starts with an empty one"
                    exit 1
                fi
                info "'${app}' has no data yet, and this server no $(db_engine_label "$leng"): it starts with an empty database on RDS"
                copy=false ;;
        esac
        if [[ "$copy" == true && "$kind" != laravel && "$force" != true ]]; then
            error "'${app}' is a ${kind} app: Cipi cannot put it in maintenance, so what it writes during the copy would stay behind — run it when the site is quiet, with --force (or --no-copy)"
            exit 1
        fi
    fi
    if db_engine_is_installed "$leng"; then
        # Its database here has another name (cipi db link): `off` goes back to it.
        [[ "$from" != none ]] || from=here
        lv=$(_awsd_local_version "$leng")
        [[ -n "$lv" ]] || { error "Could not read the version of $(db_engine_label "$leng") on this server"; exit 1; }
    else
        older=older; lv=$(_awsd_client_version "$leng")
        if [[ -z "$lv" ]]; then
            error "The $(db_engine_label "$leng") client is not on this server, and Cipi makes the database on RDS with it: sudo apt-get install -y $([[ "$leng" == pgsql ]] && echo postgresql-client || echo mariadb-client)"
            exit 1
        fi
    fi
    _awsd_ca_ensure || exit 1

    if [[ -z "$id" ]]; then
        if [[ "$ded" == true ]]; then
            id=$(_awsd_id_for database "$app" true "$eng")
        else
            id=$(_awsd_id_for database "$app" false "$eng")
            if [[ -n "$(_awsd_inst "$id")" && "$(_awsd_inst "$id" | jq -r .engine)" != "$eng" ]]; then
                error "The shared instance ${id} runs $(_awsd_inst "$id" | jq -r .engine), '${app}' needs ${eng} — --dedicated"
                exit 1
            fi
        fi
        _awsd_id_ok "$id" || { error "Could not name an RDS instance for '${app}'"; exit 1; }
    fi
    shared=$([[ "$ded" == true ]] && echo false || echo true)
    n="$app"; u="$app"; pw=$(jq -r '.password // empty' <<< "$cur"); [[ -n "$pw" ]] || pw=$(_awsd_pw)
    _aws_state_update "$app" '.database = ((.database // {}) + {instance: $i, engine: $e, name: $n, user: $u, password: $p,
            attached: false, pending: true})' \
        --arg i "$id" --arg e "$eng" --arg n "$n" --arg u "$u" --arg p "$pw" || exit 1

    rc=0; _awsd_db_instance_ensure "$id" "$eng" "$lv" "$class" "$storage" "$shared" "$app" "$nowait" "$older" || rc=$?
    if (( rc == 2 )); then
        info "The RDS instance ${id} is being created — sudo cipi aws database ${app} on finishes the move once it is available"
        return 0
    fi
    (( rc == 0 )) || exit 1

    step "Database ${n} and user ${u} on ${id}..."
    _awsd_db_user_ensure "$id" "$n" "$u" "$pw" || { error "Could not create the database of '${app}' on ${id}"; exit 1; }
    if [[ "$copy" == true ]]; then
        tables=$(_awsd_db_tables "$id" "$n" "$u" "$pw" 2>/dev/null || echo "?")
        if [[ "$tables" != 0 && "$replace" != true ]]; then
            error "The database of '${app}' on RDS already has ${tables} tables (from the last time it was there): --no-copy uses them as they are, --replace copies this server's over them"
            exit 1
        fi
    fi
    if [[ "$copy" == true ]]; then
        tmp=$(mktemp -d) || exit 1
        _awsd_down "$app"; down=true
        step "Copying ${n} to RDS..."
        if ! db_dump_database "$leng" "$n" "${tmp}/db.sql.gz"; then
            rm -rf "$tmp"; _awsd_up "$app"
            error "The dump of ${n} on this server failed — nothing was moved"; exit 1
        fi
        if ! _awsd_db_restore "$id" "${tmp}/db.sql.gz" "$n" "$u" "$pw"; then
            rm -rf "$tmp"; _awsd_up "$app"
            error "The restore on RDS failed — '${app}' still uses the database on this server"; exit 1
        fi
        rm -rf "$tmp"
    fi
    was_at=$(app_get "$app" db_at)
    _aws_state_update "$app" '.database.attached = true | .database.pending = false | .database.since = $t | .database.copied = ($c == "true")
            | .database.before = {from: $f, db_at: $w}' \
        --arg t "$(_awsd_now)" --arg c "$copy" --arg f "$from" --arg w "$was_at" || { [[ "$down" != true ]] || _awsd_up "$app"; exit 1; }
    if ! _aws_wire "$app" true; then
        _aws_state_update "$app" '.database.attached = false' || true
        [[ "$down" != true ]] || _awsd_up "$app"
        exit 1
    fi
    # Its data was not on this server, and is not now (lib/app-db.sh).
    [[ "$from" == here ]] || app_set "$app" db_at external
    _awsd_refresh "$app"
    [[ "$down" != true ]] || _awsd_up "$app"
    log_action "AWS DATABASE ON: ${app} instance=${id} copy=${copy}"
    success "'${app}' uses its database on RDS: ${id} ($(_awsd_inst "$id" | jq -r .endpoint))"
    if [[ "$from" == here ]]; then
        echo -e "  ${DIM}The database on this server stays as it was; sudo cipi aws database ${app} off --yes goes back to it${NC}"
        return 0
    fi
    if [[ "$(_awsd_db_tables "$id" "$n" "$u" "$pw" 2>/dev/null || echo "?")" == 0 ]]; then
        case "$kind" in
            wordpress) echo -e "  It is empty: open the site to install WordPress, or import a dump: ${CYAN}sudo cipi db restore ${app} <file.sql.gz>${NC}" ;;
            *)         echo -e "  It is empty: ${CYAN}sudo cipi deploy ${app}${NC} runs the migrations, or import a dump: ${CYAN}sudo cipi db restore ${app} <file.sql.gz>${NC}" ;;
        esac
    fi
    [[ "$from" == none ]] || echo -e "  ${DIM}What it had stays as it was; sudo cipi aws database ${app} off --yes goes back to $(_awsd_db_before "$from")${NC}"
}

_awsd_db_off() {   # <app> --yes
    local app="$1"; shift
    unset ARG_yes 2>/dev/null || true
    parse_args "$@"
    _aws_need_installed; _awsd_need_app "$app" database
    local st; st=$(_aws_state "$app")
    if [[ "$(jq -r '.database.attached // false' <<< "$st")" != true ]]; then
        if [[ "$(jq -r '.database.pending // false' <<< "$st")" == true ]]; then
            _aws_state_update "$app" '.database.pending = false' || exit 1
            info "'${app}' was waiting for its RDS instance: no longer"
        else
            info "'${app}' does not use RDS"
        fi
        return 0
    fi
    local from was_at leng
    from=$(jq -r '.database.before.from // "here"' <<< "$st"); was_at=$(jq -r '.database.before.db_at // ""' <<< "$st")
    leng=$([[ "$(jq -r '.database.engine // ""' <<< "$st")" == postgres ]] && echo pgsql || echo mariadb)
    # The server it was copied from may be gone since (cipi db uninstall).
    if [[ "$from" == here ]] && ! db_engine_is_installed "$leng"; then
        error "'${app}' has no database to go back to: there is no $(db_engine_label "$leng") on this server any more. One here: sudo cipi db install ${leng}; another one: sudo cipi app env ${app}"
        exit 1
    fi
    if [[ "${ARG_yes:-false}" != true ]]; then
        error "'${app}' goes back to $(_awsd_db_before "$from"), as it was on $(jq -r '.database.since // "?"' <<< "$st"): what it wrote on RDS since then stays on RDS only. Add --yes"
        exit 1
    fi
    _aws_state_update "$app" '.database.attached = false' || exit 1
    _aws_wire "$app" true || exit 1
    if [[ "$from" != here ]]; then
        if [[ -n "$was_at" ]]; then app_set "$app" db_at "$was_at"; else app_unset "$app" db_at; fi
    fi
    _awsd_refresh "$app"
    log_action "AWS DATABASE OFF: ${app}"
    success "'${app}' is back on $(_awsd_db_before "$from") — its database on RDS ($(jq -r .database.instance <<< "$st")) is kept"
}

_awsd_db_show() {   # <app>
    local app="$1" st id i
    st=$(_aws_state "$app"); id=$(jq -r '.database.instance // empty' <<< "$st")
    if [[ -z "$id" ]]; then echo -e "  Database (RDS): ${DIM}off — sudo cipi aws database ${app} on${NC}"; return 0; fi
    i=$(_awsd_inst "$id")
    local how; how=$([[ "$(jq -r '.database.attached // false' <<< "$st")" == true ]] && echo "${GREEN}in use${NC}" \
        || { [[ "$(jq -r '.database.pending // false' <<< "$st")" == true ]] && echo "${YELLOW}waiting for the instance${NC}" || echo "${YELLOW}not in use${NC}"; })
    echo -e "  Database (RDS): ${CYAN}${id}${NC} $how"
    echo -e "    $(jq -r '"\(.engine) \(.version) · \(.class) · \(if .shared then "shared" else "dedicated" end) · \(.status)"' <<< "$i")   ${DIM}$(jq -r '.endpoint // ""' <<< "$i")${NC}"
}

_awsd_db_destroy() {   # <app> --confirm=<app>
    local app="$1"; shift
    unset ARG_confirm 2>/dev/null || true
    parse_args "$@"
    _aws_refuse_panel "Deleting a database on RDS"
    _aws_need_installed; _awsd_need_app "$app" database
    [[ "${ARG_confirm:-}" == "$app" ]] || { error "Deleting needs --confirm=${app}"; exit 1; }
    local st id i n u f
    st=$(_aws_state "$app"); id=$(jq -r '.database.instance // empty' <<< "$st")
    [[ -n "$id" ]] || { info "'${app}' has no database on RDS"; return 0; }
    [[ "$(jq -r '.database.attached // false' <<< "$st")" != true ]] || { error "'${app}' uses its database on RDS — sudo cipi aws database ${app} off --yes first"; exit 1; }
    i=$(_awsd_inst "$id"); n=$(jq -r .database.name <<< "$st"); u=$(jq -r .database.user <<< "$st")
    if [[ "$(jq -r '.status // ""' <<< "$i")" == available ]]; then
        mkdir -p "$AWSD_DUMPS"; chmod 700 "$AWSD_DUMPS"
        f="${AWSD_DUMPS}/${app}-$(date -u +%Y%m%d%H%M%S).sql.gz"
        step "A last dump of ${n} on RDS: ${f}"
        _awsd_db_dump "$app" "$f" || { rm -f "$f"; error "The dump failed — nothing was deleted"; exit 1; }
        chmod 600 "$f"
        if [[ "$(jq -r .shared <<< "$i")" == true ]]; then
            step "Dropping ${n} and ${u} on ${id}..."
            if [[ "$(jq -r .engine <<< "$i")" == postgres ]]; then
                _awsd_sql "$id" "" "DROP DATABASE IF EXISTS \"${n}\"" >/dev/null && _awsd_sql "$id" "" "DROP ROLE IF EXISTS \"${u}\"" >/dev/null \
                    || { error "Could not drop ${n} on ${id}"; exit 1; }
            else
                _awsd_sql "$id" "" "DROP DATABASE IF EXISTS \`${n}\`; DROP USER IF EXISTS '${u}'@'%';" >/dev/null || { error "Could not drop ${n} on ${id}"; exit 1; }
            fi
        fi
    fi
    if [[ "$(jq -r 'if .shared == false then false else true end' <<< "$i")" == false ]]; then
        _awsd_instance_delete "$id" || exit 1
    fi
    _aws_state_update "$app" 'del(.database)' || exit 1
    log_action "AWS DATABASE DESTROY: ${app} instance=${id}"
    success "The database of '${app}' on RDS is deleted${f:+ — last dump: ${f}}"
}

# ── ElastiCache (Valkey) ─────────────────────────────────────

_awsd_cache_status() { _aws elasticache describe-replication-groups --replication-group-id "$1" | jq -r '.ReplicationGroups[0].Status // empty'; }
_awsd_ug_status()    { _aws elasticache describe-user-groups --user-group-id "$1" | jq -r '.UserGroups[0].Status // empty' | sed 's/^active$/available/'; }

_awsd_cache_user_id() { local sid; sid=$(_awsd_sid); printf 'cipi-%s-%s' "${sid:0:8}" "${1:0:26}"; }
_awsd_prefix() { printf 'cipi_%s:' "$1"; }

# What an app's user may do: its own keys and channels on a shared cache,
# without what reaches the others' (FLUSHALL, FLUSHDB, KEYS, CONFIG…);
# everything on a dedicated one.
_awsd_access() {   # <app> <shared>
    if [[ "$2" == true ]]; then
        printf 'on ~%s* &%s* +@all -@dangerous' "$(_awsd_prefix "$1")" "$(_awsd_prefix "$1")"
    else
        printf 'on ~* &* +@all'
    fi
}

_awsd_cache_instance_ensure() {   # <id> <class> <shared> <app> <nowait>
    local id="$1" class="$2" shared="$3" app="$4" nowait="$5" cur ug du sgrp out rc
    cur=$(_awsd_inst "$id")
    ug="$id"; du="${id:0:31}-default"
    if [[ -z "$cur" ]] || ! _aws elasticache describe-replication-groups --replication-group-id "$id" >/dev/null 2>&1; then
        if [[ -n "$cur" && "$(jq -r '.status // ""' <<< "$cur")" == available ]]; then
            error "The ElastiCache instance ${id} is gone — sudo cipi aws instances"
            return 1
        fi
        _awsd_net_ensure || return 1
        sgrp="cipi-$(_awsd_sid)"
        if ! _aws elasticache describe-cache-subnet-groups --cache-subnet-group-name "$sgrp" >/dev/null 2>&1; then
            # shellcheck disable=SC2046
            _awsd_run "Create the cache subnet group" elasticache create-cache-subnet-group --cache-subnet-group-name "$sgrp" \
                --cache-subnet-group-description "Cipi: the data subnets of $(_sls_instance_id)" \
                --subnet-ids $(_awsd_cfg | jq -r '.net.subnets[]') --tags $(_awsd_tags) >/dev/null || return 1
        fi
        # Every user group has a "default" user: here it can do nothing.
        if ! _aws elasticache describe-users --user-id "$du" >/dev/null 2>&1; then
            # shellcheck disable=SC2046
            _awsd_run "Create the default user" elasticache create-user --user-id "$du" --user-name default --engine valkey \
                --access-string "off -@all" --no-password-required --tags $(_awsd_tags) >/dev/null || return 1
        fi
        if ! _aws elasticache describe-user-groups --user-group-id "$ug" >/dev/null 2>&1; then
            # shellcheck disable=SC2046
            _awsd_run "Create the user group" elasticache create-user-group --user-group-id "$ug" --engine valkey \
                --user-ids "$du" --tags $(_awsd_tags) >/dev/null || return 1
        fi
        rc=0; _awsd_wait "the user group ${ug}" 300 _awsd_ug_status "$ug" || rc=$?
        (( rc == 0 )) || return 1
        _awsd_cfg_update '.instances[$i] = {kind: "cache", engine: "valkey", version: null, class: $c, shared: ($sh == "true"),
                app: (if $sh == "true" then null else $a end), port: 6379, endpoint: null, status: "creating",
                user_group: $ug, default_user: $du, created_at: $t}' \
            --arg i "$id" --arg c "$class" --arg sh "$shared" --arg a "$app" --arg ug "$ug" --arg du "$du" --arg t "$(_awsd_now)" || return 1
        _awsd_sg_sync || return 1
        step "Creating the ElastiCache instance ${id} (Valkey, ${class})..."
        # shellcheck disable=SC2046
        out=$(_awsd_run "Create the ElastiCache instance" elasticache create-replication-group --replication-group-id "$id" \
            --replication-group-description "Cipi: $([[ "$shared" == true ]] && echo "the apps of $(_sls_instance_id)" || echo "${app} on $(_sls_instance_id)")" \
            --engine valkey --cache-node-type "$class" --num-cache-clusters 1 \
            --cache-subnet-group-name "$sgrp" --security-group-ids "$(_awsd_cfg | jq -r '.net.sg')" \
            --transit-encryption-enabled --at-rest-encryption-enabled --user-group-ids "$ug" \
            --auto-minor-version-upgrade --tags $(_awsd_tags "$([[ "$shared" == true ]] || echo "$app")")) || {
            _awsd_cfg_update 'del(.instances[$i])' --arg i "$id"; _awsd_sg_sync || true; return 1; }
        log_action "AWS CACHE CREATE: ${id} ${class} shared=${shared}"
    fi
    if [[ "$nowait" == true && "$(_awsd_cache_status "$id")" != available ]]; then
        return 2
    fi
    rc=0; _awsd_wait "the ElastiCache instance ${id}" "$AWSD_WAIT" _awsd_cache_status "$id" || rc=$?
    (( rc == 0 )) || return "$rc"
    out=$(_awsd_run "Read the ElastiCache instance" elasticache describe-replication-groups --replication-group-id "$id") || return 1
    _awsd_cfg_update '.instances[$i].endpoint = $h | .instances[$i].port = ($p | tonumber) | .instances[$i].status = "available"
                      | .instances[$i].version = (if $v == "" then null else $v end)' \
        --arg i "$id" --arg h "$(jq -r '.ReplicationGroups[0].NodeGroups[0].PrimaryEndpoint.Address' <<< "$out")" \
        --arg p "$(jq -r '.ReplicationGroups[0].NodeGroups[0].PrimaryEndpoint.Port // 6379' <<< "$out")" \
        --arg v "$(jq -r '.ReplicationGroups[0].EngineVersion // ""' <<< "$out")" || return 1
}

# The app's Valkey user, in the instance's user group.
_awsd_cache_user_ensure() {   # <app> <id> <password> <shared>
    local app="$1" id="$2" pw="$3" shared="$4" uid ug rc
    uid=$(_awsd_cache_user_id "$app"); ug=$(_awsd_inst "$id" | jq -r .user_group)
    if _aws elasticache describe-users --user-id "$uid" >/dev/null 2>&1; then
        _awsd_run "Update the user ${uid}" elasticache modify-user --user-id "$uid" --passwords "$pw" \
            --access-string "$(_awsd_access "$app" "$shared")" >/dev/null || return 1
    else
        # shellcheck disable=SC2046
        _awsd_run "Create the user ${uid}" elasticache create-user --user-id "$uid" --user-name "$app" --engine valkey \
            --passwords "$pw" --access-string "$(_awsd_access "$app" "$shared")" --tags $(_awsd_tags "$app") >/dev/null || return 1
    fi
    if ! _aws elasticache describe-user-groups --user-group-id "$ug" | jq -e --arg u "$uid" '.UserGroups[0].UserIds | index($u)' >/dev/null 2>&1; then
        rc=0; _awsd_wait "the user group ${ug}" 600 _awsd_ug_status "$ug" || rc=$?
        (( rc == 0 )) || return 1
        _awsd_run "Add ${uid} to ${ug}" elasticache modify-user-group --user-group-id "$ug" --user-ids-to-add "$uid" >/dev/null || return 1
    fi
    rc=0; _awsd_wait "the user group ${ug}" 600 _awsd_ug_status "$ug" || rc=$?
    (( rc == 0 ))
}

_awsd_cache_user_remove() {   # <app> <id>
    local uid ug; uid=$(_awsd_cache_user_id "$1"); ug=$(_awsd_inst "$2" | jq -r '.user_group // empty')
    if [[ -n "$ug" ]] && _aws elasticache describe-user-groups --user-group-id "$ug" 2>/dev/null | jq -e --arg u "$uid" '.UserGroups[0].UserIds | index($u)' >/dev/null 2>&1; then
        _awsd_wait "the user group ${ug}" 600 _awsd_ug_status "$ug" || true
        _awsd_run "Remove ${uid} from ${ug}" elasticache modify-user-group --user-group-id "$ug" --user-ids-to-remove "$uid" >/dev/null || return 1
        _awsd_wait "the user group ${ug}" 600 _awsd_ug_status "$ug" || true
    fi
    if _aws elasticache describe-users --user-id "$uid" >/dev/null 2>&1; then
        _awsd_run "Delete the user ${uid}" elasticache delete-user --user-id "$uid" >/dev/null || return 1
    fi
}

_awsd_cache_on() {   # <app> [--dedicated] [--class=] [--sessions|--no-sessions] [--no-wait]
    local app="$1"; shift
    unset ARG_dedicated ARG_class ARG_sessions ARG_no_sessions ARG_no_wait 2>/dev/null || true
    parse_args "$@"
    _aws_need_installed; _awsd_need_app "$app" cache
    local st cur id ded class sessions pw rc shared
    st=$(_aws_state "$app"); cur=$(jq -c '.cache // {}' <<< "$st")
    sessions=$(jq -r '.sessions // false' <<< "$cur")
    [[ "${ARG_sessions:-false}" == true ]] && sessions=true
    [[ "${ARG_no_sessions:-false}" == true ]] && sessions=false
    id=$(jq -r '.instance // empty' <<< "$cur")
    if [[ -n "$id" ]]; then
        ded=$([[ "$(_awsd_inst "$id" | jq -r 'if .shared == false then false else true end')" == false ]] && echo true || echo false)
        if [[ -n "${ARG_dedicated:-}" && "${ARG_dedicated}" != "$ded" ]]; then
            error "'${app}' has its cache on ${id} — sudo cipi aws cache ${app} destroy --confirm=${app} first to move it"
            exit 1
        fi
    else
        ded="${ARG_dedicated:-false}"
        id=$(_awsd_id_for cache "$app" "$ded" valkey)
        _awsd_id_ok "$id" && (( ${#id} <= 40 )) || { error "Could not name an ElastiCache instance for '${app}'"; exit 1; }
    fi
    class="${ARG_class:-cache.t4g.micro}"
    _awsd_cache_class_ok "$class" || { error "Invalid node type '${class}' — like cache.t4g.micro, cache.t4g.small, cache.m7g.large"; exit 1; }
    shared=$([[ "$ded" == true ]] && echo false || echo true)
    pw=$(jq -r '.password // empty' <<< "$cur"); [[ -n "$pw" ]] || pw=$(_awsd_pw)
    _aws_state_update "$app" '.cache = ((.cache // {}) + {instance: $i, user_id: $uid, user: $u, password: $p, prefix: $px,
            sessions: ($s == "true"), attached: (.attached // false), pending: true})' \
        --arg i "$id" --arg uid "$(_awsd_cache_user_id "$app")" --arg u "$app" --arg p "$pw" --arg px "$(_awsd_prefix "$app")" \
        --arg s "$sessions" || exit 1

    rc=0; _awsd_cache_instance_ensure "$id" "$class" "$shared" "$app" "${ARG_no_wait:-false}" || rc=$?
    if (( rc == 2 )); then
        info "The ElastiCache instance ${id} is being created — sudo cipi aws cache ${app} on finishes once it is available"
        return 0
    fi
    (( rc == 0 )) || exit 1
    step "Valkey user ${app} on ${id}..."
    _awsd_cache_user_ensure "$app" "$id" "$pw" "$shared" || exit 1
    local was; was=$(jq -r '.attached // false' <<< "$cur")
    _aws_state_update "$app" '.cache.attached = true | .cache.pending = false | .cache.since = (.cache.since // $t)' --arg t "$(_awsd_now)" || exit 1
    if ! _aws_wire "$app" true; then
        [[ "$was" == true ]] || _aws_state_update "$app" '.cache.attached = false' || true
        exit 1
    fi
    _awsd_refresh "$app"
    log_action "AWS CACHE ON: ${app} instance=${id} sessions=${sessions}"
    success "'${app}' keeps its cache$([[ "$sessions" == true ]] && echo " and sessions") on ElastiCache: ${id}"
    [[ "$sessions" != true || "$(jq -r '.sessions // false' <<< "$cur")" == true ]] || echo -e "  ${DIM}Sessions moved: everyone signed in signs in again once${NC}"
    if [[ "$shared" == true ]]; then
        echo -e "  ${DIM}A shared cache: '${app}' reaches only its keys ($(_awsd_prefix "$app")*); php artisan cache:clear is refused there (it would empty the others' too) — Cache::flush() needs --dedicated${NC}"
    fi
}

_awsd_cache_off() {   # <app>
    local app="$1"
    _aws_need_installed; _awsd_need_app "$app" cache
    local st; st=$(_aws_state "$app")
    if [[ "$(jq -r '.cache.attached // false' <<< "$st")" != true ]]; then
        [[ "$(jq -r '.cache.pending // false' <<< "$st")" == true ]] && _aws_state_update "$app" '.cache.pending = false'
        info "'${app}' does not use ElastiCache"; return 0
    fi
    _aws_state_update "$app" '.cache.attached = false' || exit 1
    _aws_wire "$app" true || exit 1
    _awsd_refresh "$app"
    log_action "AWS CACHE OFF: ${app}"
    success "'${app}' is back on Valkey on this server — its user on $(jq -r .cache.instance <<< "$st") is kept"
    [[ "$(jq -r '.cache.sessions // false' <<< "$st")" != true ]] || echo -e "  ${DIM}Sessions moved back: everyone signed in signs in again once${NC}"
}

_awsd_cache_show() {   # <app>
    local app="$1" st id i
    st=$(_aws_state "$app"); id=$(jq -r '.cache.instance // empty' <<< "$st")
    if [[ -z "$id" ]]; then echo -e "  Cache (ElastiCache): ${DIM}off — sudo cipi aws cache ${app} on${NC}"; return 0; fi
    i=$(_awsd_inst "$id")
    echo -e "  Cache (ElastiCache): ${CYAN}${id}${NC} $([[ "$(jq -r '.cache.attached // false' <<< "$st")" == true ]] && echo "${GREEN}in use${NC}" || echo "${YELLOW}not in use${NC}")$([[ "$(jq -r '.cache.sessions // false' <<< "$st")" == true ]] && echo " · sessions too")"
    echo -e "    $(jq -r '"Valkey \(.version // "") · \(.class) · \(if .shared then "shared" else "dedicated" end) · \(.status)"' <<< "$i")   ${DIM}$(jq -r '.endpoint // ""' <<< "$i")${NC}"
}

_awsd_cache_destroy() {   # <app> --confirm=<app>
    local app="$1"; shift
    unset ARG_confirm 2>/dev/null || true
    parse_args "$@"
    _aws_refuse_panel "Deleting a cache on ElastiCache"
    _aws_need_installed; _awsd_need_app "$app" cache
    [[ "${ARG_confirm:-}" == "$app" ]] || { error "Deleting needs --confirm=${app}"; exit 1; }
    local st id i
    st=$(_aws_state "$app"); id=$(jq -r '.cache.instance // empty' <<< "$st")
    [[ -n "$id" ]] || { info "'${app}' has no cache on ElastiCache"; return 0; }
    [[ "$(jq -r '.cache.attached // false' <<< "$st")" != true ]] || _awsd_cache_off "$app"
    i=$(_awsd_inst "$id")
    if [[ "$(jq -r 'if .shared == false then false else true end' <<< "$i")" == false ]]; then
        _awsd_instance_delete "$id" || exit 1
    fi
    _awsd_cache_user_remove "$app" "$id" || exit 1
    _aws_state_update "$app" 'del(.cache)' || exit 1
    log_action "AWS CACHE DESTROY: ${app} instance=${id}"
    success "The cache of '${app}' on ElastiCache is deleted"
}

# ── SQS ──────────────────────────────────────────────────────

_awsd_q_name()  { printf '%s-cipi-%s' "$1" "$2"; }       # <queue> <app>
_awsd_q_url()   { printf 'https://sqs.%s.amazonaws.com/%s/%s' "$(_aws_region)" "$(_aws_account)" "$1"; }
_awsd_q_arn()   { printf 'arn:aws:sqs:%s:%s:%s' "$(_aws_region)" "$(_aws_account)" "$1"; }
_awsd_q_names() { jq -r 'if (.queues.attached // false) then (.queues.names // []) | join(",") else "" end' <<< "$1"; }

_awsd_q_ensure() {   # <app> <queue>
    local app="$1" q="$2" name dlq out
    name=$(_awsd_q_name "$q" "$app"); dlq="${name}-dlq"
    # shellcheck disable=SC2046
    _awsd_run "Create the queue ${dlq}" sqs create-queue --queue-name "$dlq" \
        --attributes MessageRetentionPeriod=1209600 \
        --tags "$(jq -nc --arg i "$(_sls_instance_id)" --arg a "$app" '{"cipi:server": $i, "cipi:app": $a}')" >/dev/null || return 1
    out=$(_awsd_run "Create the queue ${name}" sqs create-queue --queue-name "$name" \
        --attributes "$(jq -nc --arg d "$(_awsd_q_arn "$dlq")" '{VisibilityTimeout: "900", MessageRetentionPeriod: "345600",
                       RedrivePolicy: ({deadLetterTargetArn: $d, maxReceiveCount: "5"} | tojson)}')" \
        --tags "$(jq -nc --arg i "$(_sls_instance_id)" --arg a "$app" '{"cipi:server": $i, "cipi:app": $a}')") || return 1
    # A queue that existed already keeps its own attributes: Cipi's are set.
    _awsd_run "Set the queue ${name}" sqs set-queue-attributes --queue-url "$(jq -r '.QueueUrl' <<< "$out")" \
        --attributes "$(jq -nc --arg d "$(_awsd_q_arn "$dlq")" '{VisibilityTimeout: "900",
                       RedrivePolicy: ({deadLetterTargetArn: $d, maxReceiveCount: "5"} | tojson)}')" >/dev/null || return 1
}

# Laravel's workers (Supervisor, queue:work) read the queue they serve from
# SQS when it is there; otherwise from Redis when the app's queues are on it
# (cipi worker redis), from the database when they are not.
_awsd_workers_sync() {   # <app>
    local app="$1" conf names base=database
    [[ "$(_awsd_kind "$app")" == laravel ]] || return 0
    conf="${AWSD_SUPERVISOR}/${app}.conf"
    [[ -f "$conf" ]] || return 0
    names=$(_awsd_q_names "$(_aws_state "$app")")
    [[ "$(app_get "$app" queue_redis)" == true ]] && base=redis
    AWSD_APP="$app" AWSD_Q=",${names}," AWSD_BASE="$base" perl -0777 -i -pe '
        my $app = $ENV{AWSD_APP}; my $q = $ENV{AWSD_Q}; my $base = $ENV{AWSD_BASE};
        s{(\[program:\Q$app\E-worker-([^\]\n]+)\][^\[]*?artisan queue:work )(database|sqs|redis)\b}{
            $1 . (index($q, ",$2,") >= 0 ? "sqs" : $base)
        }ge' "$conf" || return 1
    if command -v supervisorctl >/dev/null 2>&1; then reload_supervisor >/dev/null 2>&1 || warn "Supervisor did not reload: cipi worker restart ${app}"; fi
    return 0
}

_awsd_queues_on() {   # <app> --names=default,pdf
    local app="$1"; shift
    unset ARG_names 2>/dev/null || true
    parse_args "$@"
    _aws_need_installed; _awsd_need_app "$app" queues
    local st cur q names created
    st=$(_aws_state "$app")
    names="${ARG_names:-$(jq -r '(.queues.names // []) | join(",")' <<< "$st")}"
    [[ -n "$names" ]] || { error "Usage: sudo cipi aws queues ${app} on --names=default[,pdf,…]"; exit 1; }
    local -a list=()
    IFS=',' read -r -a list <<< "$names"
    local -a uniq=()
    for q in "${list[@]}"; do
        q="${q// /}"; [[ -n "$q" ]] || continue
        _awsd_queue_ok "$q" || { error "Invalid queue name '${q}' — lowercase letters, digits, - and _ (36 at most)"; exit 1; }
        [[ " ${uniq[*]:-} " == *" ${q} "* ]] || uniq+=("$q")
    done
    (( ${#uniq[@]} >= 1 && ${#uniq[@]} <= 10 )) || { error "One to ten queues"; exit 1; }
    if [[ "$(_awsd_kind "$app")" == laravel && "$(app_get "$app" horizon)" == true ]]; then
        error "'${app}' runs Horizon, which works with Redis only — its queues stay where they are (cipi worker horizon disable ${app} first)"
        exit 1
    fi
    _awsd_boundary_has AppQueues "the apps' own SQS queues" || exit 1
    _aws_precheck "$app" false queues || exit 1
    for q in "${uniq[@]}"; do
        step "SQS queue $(_awsd_q_name "$q" "$app") (and its dead-letter queue)..."
        _awsd_q_ensure "$app" "$q" || exit 1
    done
    created=$(jq -c --argjson n "$(printf '%s\n' "${uniq[@]}" | jq -R -s -c 'split("\n") | map(select(. != ""))')" \
        '((.queues.created // []) + $n) | unique' <<< "$st")
    _aws_state_update "$app" '.queues = {names: $n, created: $c, attached: true, since: (.queues.since // $t)}' \
        --argjson n "$(printf '%s\n' "${uniq[@]}" | jq -R -s -c 'split("\n") | map(select(. != ""))')" \
        --argjson c "$created" --arg t "$(_awsd_now)" || exit 1
    _aws_user_sync "$app" || exit 1
    _aws_wire "$app" false || exit 1
    _awsd_workers_sync "$app" || warn "The workers of '${app}' were not updated — cipi worker restart ${app}"
    if declare -F _sls_enabled >/dev/null 2>&1 && _sls_enabled "$app"; then
        _sls_role_ensure "$app" >/dev/null || warn "The Lambda role of '${app}' does not reach the queues yet: sudo cipi serverless deploy ${app}"
    fi
    _awsd_refresh "$app"
    log_action "AWS QUEUES ON: ${app} ${uniq[*]}"
    success "'${app}' sends its jobs to SQS: $(IFS=,; echo "${uniq[*]}")"
    case "$(_awsd_kind "$app")" in
        laravel) echo -e "  ${DIM}QUEUE_CONNECTION=sqs; the workers of those queues read SQS (cipi worker add ${app} --queue=<name> for one more)${NC}" ;;
        symfony) echo -e "  ${DIM}MESSENGER_TRANSPORT_DSN is the first queue, SQS_<NAME>_DSN each of them: name them in config/packages/messenger.yaml${NC}" ;;
    esac
}

_awsd_queues_off() {   # <app>
    local app="$1" st q n left=0 out
    _aws_need_installed; _awsd_need_app "$app" queues
    st=$(_aws_state "$app")
    [[ "$(jq -r '.queues.attached // false' <<< "$st")" == true ]] || { info "'${app}' does not use SQS"; return 0; }
    while IFS= read -r q; do
        [[ -n "$q" ]] || continue
        out=$(_aws sqs get-queue-attributes --queue-url "$(_awsd_q_url "$(_awsd_q_name "$q" "$app")")" \
            --attribute-names ApproximateNumberOfMessages 2>/dev/null || echo '{}')
        n=$(jq -r '.Attributes.ApproximateNumberOfMessages // 0' <<< "$out"); [[ "$n" =~ ^[0-9]+$ ]] || n=0
        left=$(( left + n ))
    done < <(jq -r '.queues.names[]' <<< "$st")
    _aws_state_update "$app" '.queues.attached = false' || exit 1
    _aws_wire "$app" true || exit 1
    _awsd_workers_sync "$app" || true
    _aws_user_sync "$app" || exit 1
    if declare -F _sls_enabled >/dev/null 2>&1 && _sls_enabled "$app"; then _sls_role_ensure "$app" >/dev/null || true; fi
    _awsd_refresh "$app"
    log_action "AWS QUEUES OFF: ${app}"
    success "'${app}' is back on its own queue connection — the SQS queues stay"
    (( left == 0 )) || warn "About ${left} jobs are still on SQS: they wait there (sudo cipi aws queues ${app} on runs them again)"
}

_awsd_queues_show() {   # <app>
    local app="$1" st
    st=$(_aws_state "$app")
    if [[ -z "$(jq -r '.queues.created // empty' <<< "$st")" ]]; then echo -e "  Queues (SQS): ${DIM}off — sudo cipi aws queues ${app} on --names=default${NC}"; return 0; fi
    echo -e "  Queues (SQS): ${CYAN}$(jq -r '(.queues.names // []) | join(", ")' <<< "$st")${NC} $([[ "$(jq -r '.queues.attached // false' <<< "$st")" == true ]] && echo "${GREEN}in use${NC}" || echo "${YELLOW}not in use${NC}")"
    echo -e "    ${DIM}<queue>-cipi-${app}, each with <queue>-cipi-${app}-dlq after 5 failed receives${NC}"
}

_awsd_queues_json() {   # <app>
    local app="$1" st q out
    st=$(_aws_state "$app")
    [[ -n "$(jq -r '.queues.created // empty' <<< "$st")" ]] || { echo null; return 0; }
    local -a rows=()
    while IFS= read -r q; do
        [[ -n "$q" ]] || continue
        out=$(_aws sqs get-queue-attributes --queue-url "$(_awsd_q_url "$(_awsd_q_name "$q" "$app")")" \
            --attribute-names ApproximateNumberOfMessages ApproximateNumberOfMessagesNotVisible 2>/dev/null || echo '{}')
        rows+=("$(jq -c --arg q "$q" --arg n "$(_awsd_q_name "$q" "$app")" '{queue: $q, name: $n, dlq: ($n + "-dlq"),
            waiting: ((.Attributes.ApproximateNumberOfMessages // null) | if . == null then null else tonumber end),
            in_flight: ((.Attributes.ApproximateNumberOfMessagesNotVisible // null) | if . == null then null else tonumber end)}' <<< "$out")")
    done < <(jq -r '.queues.created[]' <<< "$st")
    printf '%s\n' "${rows[@]}" | jq -s -c --argjson st "$st" '{names: ($st.queues.names // []), attached: ($st.queues.attached // false),
        since: ($st.queues.since // null), queues: .}'
}

_awsd_queues_destroy() {   # <app> --confirm=<app>
    local app="$1"; shift
    unset ARG_confirm 2>/dev/null || true
    parse_args "$@"
    _aws_refuse_panel "Deleting SQS queues"
    _aws_need_installed; _awsd_need_app "$app" queues
    [[ "${ARG_confirm:-}" == "$app" ]] || { error "Deleting needs --confirm=${app}"; exit 1; }
    local st q name
    st=$(_aws_state "$app")
    [[ -n "$(jq -r '.queues.created // empty' <<< "$st")" ]] || { info "'${app}' has no SQS queues"; return 0; }
    [[ "$(jq -r '.queues.attached // false' <<< "$st")" != true ]] || _awsd_queues_off "$app"
    while IFS= read -r q; do
        [[ -n "$q" ]] || continue
        name=$(_awsd_q_name "$q" "$app")
        step "Deleting ${name} and ${name}-dlq (with what they hold)..."
        _aws sqs delete-queue --queue-url "$(_awsd_q_url "$name")" >/dev/null 2>&1 || warn "SQS did not delete ${name} (already gone?)"
        _aws sqs delete-queue --queue-url "$(_awsd_q_url "${name}-dlq")" >/dev/null 2>&1 || true
    done < <(jq -r '.queues.created[]' <<< "$st")
    _aws_state_update "$app" 'del(.queues)' || exit 1
    log_action "AWS QUEUES DESTROY: ${app}"
    success "The SQS queues of '${app}' are deleted"
}

# ── .env lines (lib/aws.sh _aws_wire) ────────────────────────

# KEY=value lines for the database, cache and queues attached, as the app's
# framework reads them. The AWS keys come from _aws_env_desired.
_awsd_env_lines() {   # <app> <target> <key id> <secret>
    local app="$1" t="$2" kid="$3" sec="$4" st kind i host port n u pw eng conn file cur names first q q_up lm
    st=$(_aws_state "$app"); kind=$(_awsd_kind "$app" 2>/dev/null) || return 0
    file=$(_aws_env_file "$app")
    if [[ "$(jq -r '.database.attached // false' <<< "$st")" == true ]]; then
        i=$(_awsd_inst "$(jq -r .database.instance <<< "$st")")
        host=$(jq -r .endpoint <<< "$i"); port=$(jq -r .port <<< "$i"); eng=$(jq -r .engine <<< "$i")
        n=$(jq -r .database.name <<< "$st"); u=$(jq -r .database.user <<< "$st"); pw=$(jq -r .database.password <<< "$st")
        case "$kind" in
            laravel)
                if [[ "$eng" == postgres ]]; then conn=pgsql; else
                    cur=$(_env_read_key "$file" DB_CONNECTION 2>/dev/null || true)
                    # From SQLite or PostgreSQL: mysql, as cipi app create writes it.
                    # Laravel has a connection named mariadb only from 11 on.
                    case "$cur" in mysql|mariadb) conn="$cur" ;; *) conn=mysql ;; esac
                fi
                printf '%s\n' "DB_CONNECTION=${conn}" "DB_HOST=${host}" "DB_PORT=${port}" "DB_DATABASE=${n}" "DB_USERNAME=${u}" "DB_PASSWORD=${pw}"
                if [[ "$eng" == postgres ]]; then echo "DB_SSLMODE=require"; else echo "MYSQL_ATTR_SSL_CA=${AWSD_CA_FILE}"; fi
                # A URL would win over the lines above.
                [[ -z "$(_env_read_key "$file" DB_URL 2>/dev/null || true)" ]] || echo "DB_URL="
                [[ -z "$(_env_read_key "$file" DATABASE_URL 2>/dev/null || true)" ]] || echo "DATABASE_URL=" ;;
            symfony)
                if [[ "$eng" == postgres ]]; then
                    echo "DATABASE_URL=postgresql://${u}:${pw}@${host}:${port}/${n}?serverVersion=$(jq -r '.version | split(".")[0]' <<< "$i")&charset=utf8&sslmode=require"
                else
                    echo "DATABASE_URL=mysql://${u}:${pw}@${host}:${port}/${n}?serverVersion=$(jq -r .version <<< "$i")$([[ "$eng" == mariadb ]] && echo "-MariaDB")&charset=utf8mb4"
                fi ;;
            wordpress)
                printf '%s\n' "DB_HOST=${host}:${port}" "DB_NAME=${n}" "DB_USER=${u}" "DB_PASSWORD=${pw}" ;;
        esac
    fi
    if [[ "$(jq -r '.cache.attached // false' <<< "$st")" == true && "$kind" != wordpress ]]; then
        i=$(_awsd_inst "$(jq -r .cache.instance <<< "$st")")
        host=$(jq -r .endpoint <<< "$i"); port=$(jq -r .port <<< "$i")
        u=$(jq -r .cache.user <<< "$st"); pw=$(jq -r .cache.password <<< "$st")
        case "$kind" in
            laravel)
                printf '%s\n' "REDIS_URL=tls://${u}:${pw}@${host}:${port}" "REDIS_HOST=${host}" "REDIS_PORT=${port}" \
                    "REDIS_USERNAME=${u}" "REDIS_PASSWORD=${pw}" "REDIS_PREFIX=$(jq -r .cache.prefix <<< "$st")"
                lm=$(_awsd_laravel_major "$app")
                if [[ -n "$lm" && "$lm" -lt 11 ]]; then echo "CACHE_DRIVER=redis"; else echo "CACHE_STORE=redis"; fi
                [[ "$(jq -r '.cache.sessions // false' <<< "$st")" != true ]] || echo "SESSION_DRIVER=redis"
                [[ "$(app_get "$app" horizon)" != true ]] || echo "HORIZON_PREFIX=$(jq -r .cache.prefix <<< "$st")horizon:" ;;
            symfony)
                echo "REDIS_URL=rediss://${u}:${pw}@${host}:${port}" ;;
        esac
    fi
    names=$(_awsd_q_names "$st")
    if [[ -n "$names" && "$kind" != wordpress ]]; then
        first="${names%%,*}"
        case "$kind" in
            laravel)
                printf '%s\n' "QUEUE_CONNECTION=sqs" "SQS_PREFIX=https://sqs.$(_aws_region).amazonaws.com/$(_aws_account)" \
                    "SQS_QUEUE=${first}" "SQS_SUFFIX=-cipi-${app}" ;;
            symfony)
                echo "MESSENGER_TRANSPORT_DSN=$(_awsd_q_url "$(_awsd_q_name "$first" "$app")")?access_key=${kid}&secret_key=$(_aws_urlencode "$sec")&auto_setup=false"
                while IFS= read -r q; do
                    [[ -n "$q" ]] || continue
                    q_up=$(tr 'a-z-' 'A-Z_' <<< "$q")
                    echo "SQS_${q_up}_DSN=$(_awsd_q_url "$(_awsd_q_name "$q" "$app")")?access_key=${kid}&secret_key=$(_aws_urlencode "$sec")&auto_setup=false"
                done < <(tr ',' '\n' <<< "$names") ;;
        esac
    fi
    return 0
}

# ── Instances ────────────────────────────────────────────────

# Delete an instance: RDS with a final snapshot (deletion protection off
# first), ElastiCache with its user group and default user.
_awsd_instance_delete() {   # <id>
    local id="$1" i snap
    i=$(_awsd_inst "$id"); [[ -n "$i" ]] || { error "No instance ${id}"; return 1; }
    if [[ "$(jq -r .kind <<< "$i")" == database ]]; then
        if _aws rds describe-db-instances --db-instance-identifier "$id" >/dev/null 2>&1; then
            snap="${id}-final-$(date -u +%Y%m%d%H%M)"
            step "Deleting the RDS instance ${id} (final snapshot ${snap})..."
            _awsd_run "Turn deletion protection off" rds modify-db-instance --db-instance-identifier "$id" \
                --no-deletion-protection --apply-immediately >/dev/null || return 1
            _awsd_run "Delete the RDS instance" rds delete-db-instance --db-instance-identifier "$id" \
                --final-db-snapshot-identifier "$snap" --no-delete-automated-backups >/dev/null || return 1
            echo -e "  ${DIM}Final snapshot: ${snap} (RDS → Snapshots; deleting it is yours)${NC}"
        fi
    else
        if _aws elasticache describe-replication-groups --replication-group-id "$id" >/dev/null 2>&1; then
            step "Deleting the ElastiCache instance ${id}..."
            _awsd_run "Delete the ElastiCache instance" elasticache delete-replication-group --replication-group-id "$id" >/dev/null || return 1
            _awsd_gone _aws elasticache describe-replication-groups --replication-group-id "$id" \
                || warn "${id} is still being deleted — its user group goes with sudo cipi aws instances destroy ${id} --confirm=${id} later"
        fi
        # The user group goes once the instance no longer uses it.
        local n=0
        while ! _aws elasticache delete-user-group --user-group-id "$(jq -r .user_group <<< "$i")" >/dev/null 2>&1; do
            _aws elasticache describe-user-groups --user-group-id "$(jq -r .user_group <<< "$i")" >/dev/null 2>&1 || break
            n=$((n + 1)); (( n > 90 )) && { warn "The user group $(jq -r .user_group <<< "$i") is still in use — delete it in the console later"; break; }
            sleep "$AWSD_POLL"
        done
        _aws elasticache delete-user --user-id "$(jq -r .default_user <<< "$i")" >/dev/null 2>&1 || true
    fi
    _awsd_cfg_update 'del(.instances[$i])' --arg i "$id" || return 1
    log_action "AWS INSTANCE DELETE: ${id}"
    _awsd_sg_sync || true
    if [[ "$(_awsd_cfg | jq '(.instances // {}) | length')" == 0 ]]; then
        info "No instance left: the data subnets and their security group go once AWS has released them (sudo cipi aws uninstall)"
    fi
}

_awsd_instances_json() {
    local cfg
    cfg=$(_awsd_cfg)
    vault_read apps.json | jq -c --argjson cfg "$cfg" '
        . as $apps
        | [($cfg.instances // {}) | to_entries[] | .key as $id | .value
           | {id: $id, kind, engine, version, class, shared, app, endpoint, port, status, created_at,
              apps: [$apps | to_entries[] | select((.value.aws.database.instance // "") == $id or (.value.aws.cache.instance // "") == $id) | .key]}]
        | {network: (if ($cfg.net // null) == null then null else ($cfg.net | {vpc, subnets, cidrs, sg}) end), instances: .}'
}

_awsd_instances_cmd() {   # [--json] | destroy <id> --confirm=<id>
    if [[ "${1:-}" == destroy ]]; then
        shift
        local id="${1:-}"; shift || true
        unset ARG_confirm 2>/dev/null || true
        parse_args "$@"
        _aws_refuse_panel "Deleting an instance"
        _aws_need_installed; _awsd_libs
        [[ -n "$id" && -n "$(_awsd_inst "$id")" ]] || { error "No instance '${id}' — sudo cipi aws instances"; exit 1; }
        [[ "${ARG_confirm:-}" == "$id" ]] || { error "Deleting needs --confirm=${id}"; exit 1; }
        local users; users=$(_awsd_users_of "$id" | paste -sd' ' -)
        [[ -z "$users" ]] || { error "${id} is used by: ${users} — sudo cipi aws database|cache <app> destroy --confirm=<app> first"; exit 1; }
        _awsd_instance_delete "$id" || exit 1
        success "${id} is deleted"
        return 0
    fi
    _aws_need_installed; _awsd_libs
    unset ARG_json 2>/dev/null || true
    parse_args "$@"
    if [[ "${ARG_json:-false}" == true ]]; then _awsd_instances_json; return 0; fi
    local j; j=$(_awsd_instances_json)
    echo -e "\n${BOLD}AWS instances — RDS and ElastiCache${NC}"
    if [[ "$(jq '.instances | length' <<< "$j")" == 0 ]]; then
        echo -e "  ${DIM}none — sudo cipi aws database|cache <app> on creates the shared one${NC}\n"; return 0
    fi
    jq -r '.instances[] | "  \(.id)  \(if .kind == "database" then "RDS " + .engine else "ElastiCache Valkey" end) \(.version // "") · \(.class) · \(if .shared then "shared" else "dedicated" end) · \(.status)\n    apps: \(if (.apps | length) == 0 then "none" else (.apps | join(", ")) end)"' <<< "$j"
    echo -e "\n  ${DIM}RDS and ElastiCache cost by the hour, used or not: delete what no app uses — sudo cipi aws instances destroy <id> --confirm=<id>${NC}\n"
}

# ── Commands ─────────────────────────────────────────────────

_awsd_db_cmd() {   # <app> [on|off|status|destroy] …
    local app="${1:-}" sub="${2:-status}"
    [[ -n "$app" ]] || { error "Usage: sudo cipi aws database <app> on [--dedicated] [--class=] [--engine=] [--no-copy|--replace] | off --yes | status | destroy --confirm=<app>"; exit 1; }
    shift; [[ $# -gt 0 ]] && shift
    case "$sub" in
        on)      _awsd_db_on "$app" "$@" ;;
        off)     _awsd_db_off "$app" "$@" ;;
        status)
            _aws_need_installed; _awsd_need_app "$app" database
            if [[ " $* " == *" --json "* ]]; then _awsd_db_json "$app"; else _awsd_db_show "$app"; fi ;;
        destroy) _awsd_db_destroy "$app" "$@" ;;
        *) error "Unknown: sudo cipi aws database <app> ${sub}"; exit 1 ;;
    esac
}

_awsd_cache_cmd() {
    local app="${1:-}" sub="${2:-status}"
    [[ -n "$app" ]] || { error "Usage: sudo cipi aws cache <app> on [--dedicated] [--class=] [--sessions] | off | status | destroy --confirm=<app>"; exit 1; }
    shift; [[ $# -gt 0 ]] && shift
    case "$sub" in
        on)      _awsd_cache_on "$app" "$@" ;;
        off)     _awsd_cache_off "$app" ;;
        status)
            _aws_need_installed; _awsd_need_app "$app" cache
            if [[ " $* " == *" --json "* ]]; then _awsd_cache_json "$app"; else _awsd_cache_show "$app"; fi ;;
        destroy) _awsd_cache_destroy "$app" "$@" ;;
        *) error "Unknown: sudo cipi aws cache <app> ${sub}"; exit 1 ;;
    esac
}

_awsd_queues_cmd() {
    local app="${1:-}" sub="${2:-status}"
    [[ -n "$app" ]] || { error "Usage: sudo cipi aws queues <app> on --names=default[,pdf] | off | status | destroy --confirm=<app>"; exit 1; }
    shift; [[ $# -gt 0 ]] && shift
    case "$sub" in
        on)      _awsd_queues_on "$app" "$@" ;;
        off)     _awsd_queues_off "$app" ;;
        status)
            _aws_need_installed; _awsd_need_app "$app" queues
            if [[ " $* " == *" --json "* ]]; then _awsd_queues_json "$app"; else _awsd_queues_show "$app"; fi ;;
        destroy) _awsd_queues_destroy "$app" "$@" ;;
        *) error "Unknown: sudo cipi aws queues <app> ${sub}"; exit 1 ;;
    esac
}

# ── JSON (never a password) ──────────────────────────────────

_awsd_db_json() {   # <app>
    local st id
    st=$(_aws_state "$1"); id=$(jq -r '.database.instance // empty' <<< "$st")
    [[ -n "$id" ]] || { echo null; return 0; }
    jq -n --argjson d "$(jq -c '.database' <<< "$st")" --argjson i "$(_awsd_inst "$id" || echo '{}')" '
        {instance: $d.instance, engine: $d.engine, name: $d.name, user: $d.user, attached: ($d.attached // false),
         pending: ($d.pending // false), since: ($d.since // null), copied: $d.copied,
         shared: $i.shared, class: ($i.class // null), version: ($i.version // null),
         status: ($i.status // null), endpoint: ($i.endpoint // null), port: ($i.port // null)}'
}

_awsd_cache_json() {   # <app>
    local st id
    st=$(_aws_state "$1"); id=$(jq -r '.cache.instance // empty' <<< "$st")
    [[ -n "$id" ]] || { echo null; return 0; }
    jq -n --argjson c "$(jq -c '.cache' <<< "$st")" --argjson i "$(_awsd_inst "$id" || echo '{}')" '
        {instance: $c.instance, user: $c.user, prefix: $c.prefix, sessions: ($c.sessions // false),
         attached: ($c.attached // false), pending: ($c.pending // false), since: ($c.since // null),
         shared: $i.shared, class: ($i.class // null), version: ($i.version // null),
         status: ($i.status // null), endpoint: ($i.endpoint // null), port: ($i.port // null)}'
}

# ── cipi.yml (called by lib/aws.sh _aws_yml_plan / _aws_yml_apply) ──

# Actions: "aws-database|on:<dedicated>,<class>|…", "aws-cache|on:<dedicated>,<class>,<sessions>|…",
# "aws-cache|off:|…", "aws-queues|on:<a,b>|…", "aws-queues|off:|…".
_awsd_yml_plan() {   # <app> <aws json> <auto: true|false>
    local app="$1" want="$2" auto="$3" st kind w ded class sess cur names cn from="" leng=""
    st=$(_aws_state "$app")
    kind=$(_awsd_kind "$app" 2>/dev/null || echo "")

    if jq -e 'has("database") and .database != null' <<< "$want" >/dev/null; then
        w=$(jq -c '.database' <<< "$want"); ded=$(jq -r '.dedicated // false' <<< "$w"); class=$(jq -r '.class // "db.t4g.micro"' <<< "$w")
        if [[ -z "$kind" ]]; then
            _YML_BLOCKERS+=("aws.database: '${app}' is a $(app_kind "$app") app — RDS is wired into Laravel, Symfony and WordPress apps")
        elif [[ "$(jq -r '.database.attached // false' <<< "$st")" != true ]]; then
            cur=$(jq -r '.database.instance // empty' <<< "$st")
            IFS=$'\t' read -r _ leng < <(_awsd_db_engine "$app"); from=$(_awsd_db_source "$app" "$leng")
            if [[ -n "$cur" && "$(_awsd_inst "$cur" | jq -r 'if .shared == false then false else true end')" == "$ded" ]]; then
                _YML_BLOCKERS+=("aws.database: '${app}' has its database on ${cur} ($([[ "$ded" == true ]] && echo shared || echo dedicated)) — sudo cipi aws database ${app} destroy --confirm=${app} first")
            elif [[ "$auto" == true ]]; then
                _YML_BLOCKERS+=("aws.database: moving the database of '${app}' to RDS puts it in maintenance during the copy — run it yourself: sudo cipi yml apply ${app}, or sudo cipi aws database ${app} on")
            elif [[ "$from" == sqlite || "$from" == external ]]; then
                _YML_BLOCKERS+=("aws.database: the data of '${app}' is not in a database of this server, and is not copied to RDS — start with an empty one there yourself: sudo cipi aws database ${app} on --no-copy")
            elif [[ "$from" == none ]] && ! db_engine_is_installed "$leng"; then
                _YML_ACTIONS+=("aws-database|on:${ded},${class}|AWS RDS: an empty database for '${app}' on $([[ "$ded" == true ]] && echo "an instance of its own" || echo "the server's shared instance") — fixed monthly cost")
            elif [[ "$kind" != laravel && -z "$cur" ]]; then
                _YML_BLOCKERS+=("aws.database: '${app}' is a ${kind} app and has no maintenance mode — move it yourself when the site is quiet: sudo cipi aws database ${app} on --force")
            else
                _YML_ACTIONS+=("aws-database|on:${ded},${class}|AWS RDS: copy the database of '${app}' to $([[ "$ded" == true ]] && echo "an instance of its own" || echo "the server's shared instance") — fixed monthly cost; maintenance during the copy")
            fi
        fi
    elif [[ "$(jq -r '.database.attached // false' <<< "$st")" == true ]]; then
        _YML_BLOCKERS+=("aws.database left out, but '${app}' uses its database on RDS: going back leaves what it wrote there behind — sudo cipi aws database ${app} off --yes")
    fi

    if jq -e 'has("cache") and .cache != null' <<< "$want" >/dev/null; then
        w=$(jq -c '.cache' <<< "$want"); ded=$(jq -r '.dedicated // false' <<< "$w"); class=$(jq -r '.class // "cache.t4g.micro"' <<< "$w")
        sess=$(jq -r '.sessions // false' <<< "$w")
        if [[ -z "$kind" || "$kind" == wordpress ]]; then
            _YML_BLOCKERS+=("aws.cache: ElastiCache is wired into Laravel and Symfony apps")
        else
            cur=$(jq -r '.cache.instance // empty' <<< "$st")
            if [[ -n "$cur" && "$(_awsd_inst "$cur" | jq -r 'if .shared == false then false else true end')" == "$ded" ]]; then
                _YML_BLOCKERS+=("aws.cache: '${app}' has its cache on ${cur} ($([[ "$ded" == true ]] && echo shared || echo dedicated)) — sudo cipi aws cache ${app} destroy --confirm=${app} first")
            elif [[ "$(jq -r '.cache.attached // false' <<< "$st")" != true || "$(jq -r '.cache.sessions // false' <<< "$st")" != "$sess" ]]; then
                local target=""
                if [[ -n "$cur" ]]; then target="$cur"; elif [[ "$ded" != true ]]; then target=$(_awsd_id_for cache "$app" false valkey); fi
                if [[ "$auto" == true && ( -z "$target" || "$(_awsd_inst "$target" | jq -r '.status // ""')" != available ) ]]; then
                    _YML_BLOCKERS+=("aws.cache: creating an ElastiCache instance takes about ten minutes — run it yourself: sudo cipi yml apply ${app}")
                else
                    # An assignment takes the status of its last $(…): the
                    # note is worked out first, not in a $(…) of its own.
                    local relogin=""
                    if [[ "$sess" == true && "$(jq -r '.cache.sessions // false' <<< "$st")" != true ]]; then
                        relogin=" — everyone signs in again once"
                    fi
                    _YML_ACTIONS+=("aws-cache|on:${ded},${class},${sess}|AWS ElastiCache: cache$([[ "$sess" == true ]] && echo " and sessions") of '${app}' on $([[ "$ded" == true ]] && echo "an instance of its own" || echo "the server's shared instance")${relogin}")
                fi
            fi
        fi
    elif [[ "$(jq -r '.cache.attached // false' <<< "$st")" == true ]]; then
        _YML_ACTIONS+=("aws-cache|off:|AWS ElastiCache: back to Valkey on this server (the user on $(jq -r .cache.instance <<< "$st") is kept)")
    fi

    if jq -e 'has("queues") and .queues != null and (.queues | length) > 0' <<< "$want" >/dev/null; then
        names=$(jq -r '.queues | join(",")' <<< "$want"); cn=$(_awsd_q_names "$st")
        if [[ -z "$kind" || "$kind" == wordpress ]]; then
            _YML_BLOCKERS+=("aws.queues: SQS is wired into Laravel and Symfony apps")
        elif [[ "$kind" == laravel && "$(app_get "$app" horizon)" == true ]]; then
            _YML_BLOCKERS+=("aws.queues: '${app}' runs Horizon, which works with Redis only")
        elif [[ "$names" != "$cn" ]]; then
            _YML_ACTIONS+=("aws-queues|on:${names}|AWS SQS: the jobs of '${app}' on ${names} (each with a dead-letter queue)")
        fi
    elif [[ -n "$(_awsd_q_names "$st")" ]]; then
        _YML_ACTIONS+=("aws-queues|off:|AWS SQS: back to the app's own queue connection (the queues and what they hold are kept)")
    fi
    return 0
}

_awsd_yml_apply() {   # <app> <aws-database|aws-cache|aws-queues> <on:…|off:>
    local app="$1" kind="$2" op="${3%%:*}" arg="${3#*:}" ded class sess
    case "${kind}:${op}" in
        aws-database:on)
            IFS=',' read -r ded class <<< "$arg"
            _awsd_db_on "$app" "--dedicated=${ded:-false}" "--class=${class:-db.t4g.micro}" ;;
        aws-cache:on)
            IFS=',' read -r ded class sess <<< "$arg"
            if [[ "${sess:-false}" == true ]]; then
                _awsd_cache_on "$app" "--dedicated=${ded:-false}" "--class=${class:-cache.t4g.micro}" --sessions
            else
                _awsd_cache_on "$app" "--dedicated=${ded:-false}" "--class=${class:-cache.t4g.micro}" --no-sessions
            fi ;;
        aws-cache:off)   _awsd_cache_off "$app" ;;
        aws-queues:on)   _awsd_queues_on "$app" "--names=${arg}" ;;
        aws-queues:off)  _awsd_queues_off "$app" ;;
        *) error "Unknown aws action ${kind} ${op}"; return 1 ;;
    esac
}
