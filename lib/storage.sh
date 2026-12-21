#!/bin/bash
#############################################
# Cipi Storage — S3 object storage beside the apps, shared between them
#
#   cipi storage [status] [--json]
#   cipi storage install [--data=/var/lib/cipi/storage]
#   cipi storage bucket create <name> [--quota=5G] [--max-objects=N]
#   cipi storage bucket delete <name> [--yes] | list | show <name> | quota <name> <size|none> [--max-objects=<n|none>]
#   cipi storage key create <name> | delete <key> [--yes] | list | show <key> [--secret]
#   cipi storage allow <bucket> <key> [--scope=read|write|read-write|full]
#   cipi storage deny <bucket> <key>
#   cipi storage link <bucket> <app> [--scope=read-write] [--no-env]     the app gets a key of its own on the bucket
#   cipi storage unlink <bucket> <app>
#   cipi storage lifecycle <bucket> [--expire-days=N [--prefix=tmp/]] [--abort-days=N] | off
#   cipi storage cors <bucket> <origin>… | off
#   cipi storage public <bucket> on [--domain=media.example.com] | off   read by anyone, as a site
#   cipi storage endpoint <domain> | off                                  the S3 API on a domain, for other servers
#   cipi storage export <bucket> <file.tar.gz> | import <bucket> <file.tar.gz>
#   cipi storage uninstall [--purge] [--yes]
#
# Garage (Deuxfleurs) on this server, one node: the S3 API on 127.0.0.1:3900,
# reached by the apps without leaving the server. A bucket has a quota and
# keys; a key has a scope on each bucket — read, write, read-write, full.
#
# One bucket, several apps: `link` gives each app a key of its own on the
# same bucket and writes AWS_* between two marker lines of its .env. A
# multi-tenant project shares its storage; each app's key can be taken back
# without touching the others.
#
# From outside, two separate things: `endpoint` puts the S3 API on a domain
# with HTTPS — a key is still asked; `public` lets anyone read one bucket, as
# a site on a domain. Neither is on until asked.
#
# What Garage does not have: IAM policies, ACLs on single objects, versions
# of an object, object lock. Access is a key's scope on a bucket, public or
# not, and CORS. An object written over is gone: back the buckets up
# (cipi backup profile add … --scope=storage --buckets=…).
#############################################

[[ -z "${STORAGE_VERSION:-}" ]]  && readonly STORAGE_VERSION="v2.4.1"
[[ -z "${STORAGE_BIN:-}" ]]      && readonly STORAGE_BIN="/usr/local/bin/cipi-garage"
[[ -z "${STORAGE_ETC:-}" ]]      && readonly STORAGE_ETC="/etc/cipi-storage"
[[ -z "${STORAGE_DATA:-}" ]]     && readonly STORAGE_DATA="/var/lib/cipi/storage"
[[ -z "${STORAGE_USER:-}" ]]     && readonly STORAGE_USER="cipi-storage"
[[ -z "${STORAGE_ADMIN:-}" ]]    && readonly STORAGE_ADMIN="http://127.0.0.1:3903"
[[ -z "${STORAGE_S3:-}" ]]       && readonly STORAGE_S3="http://127.0.0.1:3900"
[[ -z "${STORAGE_WEB:-}" ]]      && readonly STORAGE_WEB="127.0.0.1:3902"
[[ -z "${STORAGE_REGION:-}" ]]   && readonly STORAGE_REGION="garage"
[[ -z "${STORAGE_SITES:-}" ]]    && readonly STORAGE_SITES="${CIPI_NGINX_SITES:-/etc/nginx/sites-available}"
[[ -z "${STORAGE_ENABLED:-}" ]]  && readonly STORAGE_ENABLED="/etc/nginx/sites-enabled"
[[ -z "${STORAGE_UNIT:-}" ]]     && readonly STORAGE_UNIT="/etc/systemd/system/cipi-storage.service"
[[ -z "${STORAGE_HOME_ROOT:-}" ]] && readonly STORAGE_HOME_ROOT="/home"
readonly STORAGE_SYSTEM_KEY="cipi-system"

_st_state() { vault_read storage.json 2>/dev/null | jq -c 'if type == "object" then . else {} end' 2>/dev/null || echo '{}'; }
_st_save() { vault_write storage.json; }
storage_installed() { [[ "$(_st_state | jq -r '.admin_token // ""')" != "" ]]; }
_st_is_json() { [[ " $* " == *" --json "* ]]; }
_st_need() { storage_installed || { error "Cipi Storage is not installed on this server: cipi storage install"; exit 1; }; }
_st_bucket_ok() { [[ "${1:-}" =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ && "$1" != *..* ]]; }
_st_keyname_ok() { [[ "${1:-}" =~ ^[a-z0-9][a-z0-9._-]{0,62}$ ]]; }
_st_bytes() {   # 5G, 500M, 1T → bytes; none → null
    local v="${1:-}"
    [[ "$v" == none || "$v" == 0 ]] && { echo null; return 0; }
    [[ "$v" =~ ^([1-9][0-9]{0,6})([MGT])$ ]] || return 1
    case "${BASH_REMATCH[2]}" in M) echo $(( BASH_REMATCH[1] * 1000000 )) ;; G) echo $(( BASH_REMATCH[1] * 1000000000 )) ;; T) echo $(( BASH_REMATCH[1] * 1000000000000 )) ;; esac
}

# Garage's admin API (v2): a method, a path, a body. Its answer on stdout; 1 when it says no.
_st_api() {   # <GET|POST> <path?query> [json]
    local token out code
    token=$(_st_state | jq -r '.admin_token // ""'); [[ -n "$token" ]] || return 1
    out=$(curl -sS --noproxy '*' --max-time 30 -X "$1" -H "Authorization: Bearer ${token}" ${3:+-H "Content-Type: application/json" --data "$3"} -w '\n%{http_code}' "${STORAGE_ADMIN}${2}" 2>/dev/null) || return 1
    code="${out##*$'\n'}"; out="${out%$'\n'*}"
    [[ "$code" == 2* ]] || { [[ -n "${STORAGE_DEBUG:-}" ]] && echo "storage api $1 $2 → ${code}: ${out:0:200}" >&2; return 1; }
    printf '%s\n' "$out"
}
_st_bucket() { _st_api GET "/v2/GetBucketInfo?globalAlias=${1}"; }   # <name> → its info
_st_bucket_id() { _st_bucket "$1" | jq -r '.id // empty'; }
# A key by its id or by its name → its id.
_st_key_id() {
    local k="$1"
    [[ "$k" =~ ^GK[0-9a-f]{24}$ ]] && { echo "$k"; return 0; }
    _st_api GET /v2/ListKeys | jq -r --arg n "$k" '[.[] | select(.name == $n)] | if length == 1 then .[0].id else empty end'
}
_st_scope_perms() {   # <scope> → {"read":…,"write":…,"owner":…}
    case "$1" in
        read) echo '{"read":true,"write":false,"owner":false}' ;; write) echo '{"read":false,"write":true,"owner":false}' ;;
        read-write|rw) echo '{"read":true,"write":true,"owner":false}' ;; full|owner) echo '{"read":true,"write":true,"owner":true}' ;; *) return 1 ;;
    esac
}
_st_scope_name() { jq -r 'if .owner then "full" elif .read and .write then "read-write" elif .read then "read" elif .write then "write" else "none" end'; }
_st_grant() {   # <bucket id> <key id> <scope> — exactly that scope: what it had and is not in it is taken away
    local want deny
    want=$(_st_scope_perms "$3") || return 1
    deny=$(jq -c 'map_values(not)' <<< "$want")
    _st_api POST /v2/DenyBucketKey "$(jq -nc --arg b "$1" --arg k "$2" --argjson p "$deny" '{bucketId: $b, accessKeyId: $k, permissions: $p}')" >/dev/null || return 1
    _st_api POST /v2/AllowBucketKey "$(jq -nc --arg b "$1" --arg k "$2" --argjson p "$want" '{bucketId: $b, accessKeyId: $k, permissions: $p}')" >/dev/null
}
# The S3 API itself, as the system key — for what the admin API has not: lifecycle, CORS, the objects.
_st_s3() {
    local s; s=$(_st_state)
    AWS_ACCESS_KEY_ID="$(jq -r '.system_key.id' <<< "$s")" AWS_SECRET_ACCESS_KEY="$(jq -r '.system_key.secret' <<< "$s")" AWS_DEFAULT_REGION="$STORAGE_REGION" AWS_EC2_METADATA_DISABLED=true \
        aws --endpoint-url "$STORAGE_S3" "$@"
}
_st_own() {   # <bucket id> — the system key owns every bucket: backups, lifecycle and CORS go through it
    _st_api POST /v2/AllowBucketKey "$(jq -nc --arg b "$1" --arg k "$(_st_state | jq -r '.system_key.id')" '{bucketId: $b, accessKeyId: $k, permissions: {read: true, write: true, owner: true}}')" >/dev/null
}

storage_bucket_names() { storage_installed || return 0; _st_api GET /v2/ListBuckets 2>/dev/null | jq -r '.[] | .globalAliases[0] // empty' | sort || true; }

storage_bucket_json() {   # <name>
    local b s name="$1" life cors
    b=$(_st_bucket "$name") || return 1; s=$(_st_state)
    life=$(_st_s3 s3api get-bucket-lifecycle-configuration --bucket "$name" --output json 2>/dev/null | jq -c '.Rules // []' 2>/dev/null || echo '[]'); [[ -n "$life" ]] || life='[]'
    cors=$(_st_s3 s3api get-bucket-cors --bucket "$name" --output json 2>/dev/null | jq -c '[.CORSRules[]?.AllowedOrigins[]?] | unique' 2>/dev/null || echo '[]'); [[ -n "$cors" ]] || cors='[]'
    jq -n --arg n "$name" --argjson b "$b" --argjson s "$s" --argjson life "$life" --argjson cors "$cors" --arg sys "$STORAGE_SYSTEM_KEY" '
        {name: $n, id: $b.id, objects: ($b.objects // 0), bytes: ($b.bytes // 0), unfinished_uploads: ($b.unfinishedUploads // 0),
         quota: {bytes: ($b.quotas.maxSize // null), objects: ($b.quotas.maxObjects // null)},
         public: ($b.websiteAccess // false), domain: ($s.public[$n].domain // null),
         keys: [$b.keys[]? | select(.name != $sys) | {id: .accessKeyId, name: .name, scope: (.permissions | if .owner then "full" elif .read and .write then "read-write" elif .read then "read" elif .write then "write" else "none" end)} | select(.scope != "none")],
         apps: [$s.links // {} | to_entries[] | select(.value | has($n)) | .key],
         lifecycle: {expire_days: ([$life[] | select(.Status == "Enabled" and .Expiration.Days != null)][0].Expiration.Days // null),
                     expire_prefix: ([$life[] | select(.Status == "Enabled" and .Expiration.Days != null)][0] | (.Filter.Prefix // .Prefix // "")),
                     abort_days: ([$life[] | select(.Status == "Enabled" and .AbortIncompleteMultipartUpload != null)][0].AbortIncompleteMultipartUpload.DaysAfterInitiation // null)},
         cors: $cors}'
}

storage_status_json() {
    local s running=false health="" buckets='[]' n
    s=$(_st_state)
    if storage_installed; then
        health=$(_st_api GET /v2/GetClusterHealth 2>/dev/null | jq -r '.status // ""' 2>/dev/null || true); [[ -n "$health" ]] && running=true
        if [[ "$running" == true ]]; then
            while IFS= read -r n; do [[ -n "$n" ]] && buckets=$(jq -c --argjson b "$(storage_bucket_json "$n" 2>/dev/null || echo null)" 'if $b then . + [$b] else . end' <<< "$buckets"); done < <(storage_bucket_names)
        fi
    fi
    jq -n --argjson s "$s" --argjson r "$running" --arg h "$health" --argjson b "$buckets" --arg v "$STORAGE_VERSION" --arg s3 "$STORAGE_S3" --arg region "$STORAGE_REGION" '
        {installed: ($s.admin_token != null), running: $r, health: (if $h == "" then null else $h end), engine: "garage", version: ($s.version // $v), s3_endpoint: $s3, region: $region,
         endpoint: ($s.endpoint // null), data: ($s.data // null), since: ($s.since // null),
         buckets: $b, totals: {buckets: ($b | length), objects: ([$b[].objects] | add // 0), bytes: ([$b[].bytes] | add // 0)}}'
}

_st_status() {
    local j; j=$(storage_status_json)
    if _st_is_json "$@"; then jq . <<< "$j"; return 0; fi
    echo ""
    if [[ "$(jq -r '.installed' <<< "$j")" != true ]]; then echo -e "  Cipi Storage is not installed: S3 object storage beside the apps.  ${DIM}cipi storage install${NC}\n"; return 0; fi
    echo -e "  Cipi Storage is $(jq -r 'if .running then "'"${GREEN}running${NC}"'" else "'"${RED}not answering${NC}"'" end' <<< "$j") — Garage $(jq -r '.version' <<< "$j"), S3 on $(jq -r '.s3_endpoint' <<< "$j")$(jq -r 'if .endpoint then " and https://" + .endpoint else " (this server only)" end' <<< "$j")"
    [[ "$(jq '.buckets | length' <<< "$j")" == 0 ]] && { echo -e "  No bucket yet: cipi storage bucket create media\n"; return 0; }
    echo ""; printf "  %-24s %-9s %-10s %-12s %-8s %s\n" "BUCKET" "OBJECTS" "SIZE" "QUOTA" "PUBLIC" "APPS / KEYS"
    jq -r '.buckets[] | [.name, (.objects | tostring), (.bytes | tostring), ((.quota.bytes // 0) | tostring), (if .public then (.domain // "yes") else "-" end), ((.apps + [.keys[] | .name + ":" + .scope]) | unique | join(" "))] | @tsv' <<< "$j" \
        | while IFS=$'\t' read -r n o b q p k; do printf "  %-24s %-9s %-10s %-12s %-8s %s\n" "$n" "$o" "$(numfmt --to=si "$b" 2>/dev/null || echo "$b")" "$([[ "$q" == 0 ]] && echo "-" || numfmt --to=si "$q" 2>/dev/null)" "$p" "$k"; done
    echo ""
}

_st_install() {
    unset ARG_data ARG_sha256 2>/dev/null || true; parse_args "$@"
    storage_installed && { info "Cipi Storage is installed already: cipi storage"; return 0; }
    local data="${ARG_data:-$STORAGE_DATA}" arch url tmp sum admin rpc metrics
    [[ "$data" =~ ^/[A-Za-z0-9._/-]{1,200}$ && "$data" != *..* ]] || { error "--data is a folder of this server: /var/lib/cipi/storage, /mnt/volume/storage"; exit 1; }
    if [[ -z "${STORAGE_NO_DOWNLOAD:-}" ]]; then
        case "$(uname -m)" in x86_64) arch="x86_64-unknown-linux-musl" ;; aarch64) arch="aarch64-unknown-linux-musl" ;; *) error "Garage has no build for $(uname -m)"; exit 1 ;; esac
        url="https://garagehq.deuxfleurs.fr/_releases/${STORAGE_VERSION}/${arch}/garage"
        step "Downloading Garage ${STORAGE_VERSION}..."
        tmp=$(mktemp) || exit 1
        curl -fsSL --max-time 300 -o "$tmp" "$url" || { rm -f "$tmp"; error "Garage could not be downloaded (${url})"; exit 1; }
        sum=$(sha256sum "$tmp" | cut -d' ' -f1)
        if [[ -n "${ARG_sha256:-}" && "${ARG_sha256,,}" != "$sum" ]]; then rm -f "$tmp"; error "The download is not the file expected (sha256 ${sum}, asked ${ARG_sha256}) — nothing installed"; exit 1; fi
        "$tmp" --version >/dev/null 2>&1 || chmod +x "$tmp"; "$tmp" --version 2>/dev/null | grep -qi garage || { rm -f "$tmp"; error "What was downloaded is not Garage — nothing installed"; exit 1; }
        install -m 755 "$tmp" "$STORAGE_BIN"; rm -f "$tmp"
        command -v aws >/dev/null 2>&1 || { declare -f cipi_apt_install >/dev/null 2>&1 && cipi_apt_install awscli >/dev/null 2>&1 || true; }
        id "$STORAGE_USER" >/dev/null 2>&1 || useradd --system --home "$data" --shell /usr/sbin/nologin "$STORAGE_USER" 2>/dev/null || true
    fi
    install -d -m 750 "$STORAGE_ETC"; chgrp "$STORAGE_USER" "$STORAGE_ETC" 2>/dev/null || true
    install -d -m 750 "$data" "${data}/meta" "${data}/data"; chown -R "$STORAGE_USER" "$data" 2>/dev/null || true
    admin=$(openssl rand -base64 32 | tr -d '/+=' | head -c 40); rpc=$(openssl rand -hex 32); metrics=$(openssl rand -base64 32 | tr -d '/+=' | head -c 40)
    # Every listener on 127.0.0.1: nothing of it is reached from outside until nginx is told (endpoint, public).
    printf '%s\n' "# Managed by Cipi (cipi storage)." "metadata_dir = \"${data}/meta\"" "data_dir = \"${data}/data\"" "db_engine = \"sqlite\"" "replication_factor = 1" \
        "rpc_bind_addr = \"127.0.0.1:3901\"" "rpc_public_addr = \"127.0.0.1:3901\"" "rpc_secret = \"${rpc}\"" "" "[s3_api]" "s3_region = \"${STORAGE_REGION}\"" "api_bind_addr = \"${STORAGE_S3#http://}\"" "root_domain = \".s3.cipi.internal\"" \
        "" "[s3_web]" "bind_addr = \"${STORAGE_WEB}\"" "root_domain = \".web.cipi.internal\"" "index = \"index.html\"" "" "[admin]" "api_bind_addr = \"${STORAGE_ADMIN#http://}\"" "admin_token = \"${admin}\"" "metrics_token = \"${metrics}\"" > "${STORAGE_ETC}/garage.toml"
    chmod 640 "${STORAGE_ETC}/garage.toml"; chgrp "$STORAGE_USER" "${STORAGE_ETC}/garage.toml" 2>/dev/null || true
    jq -n -c --arg a "$admin" --arg d "$data" --arg v "$STORAGE_VERSION" --arg sum "${sum:-}" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{admin_token: $a, data: $d, version: $v, sha256: (if $sum == "" then null else $sum end), since: $t, links: {}, public: {}}' | _st_save
    if [[ -z "${STORAGE_NO_SERVICE:-}" ]]; then
        printf '%s\n' "# Written by Cipi (cipi storage install)." "[Unit]" "Description=Cipi Storage (Garage, S3-compatible)" "After=network-online.target" "Wants=network-online.target" "" "[Service]" "User=${STORAGE_USER}" "Group=${STORAGE_USER}" \
            "ExecStart=${STORAGE_BIN} -c ${STORAGE_ETC}/garage.toml server" "Restart=on-failure" "RestartSec=5" "NoNewPrivileges=true" "PrivateTmp=true" "ProtectSystem=full" "LimitNOFILE=65536" "" "[Install]" "WantedBy=multi-user.target" > "$STORAGE_UNIT"
        systemctl daemon-reload >/dev/null 2>&1 || true; systemctl enable --now cipi-storage >/dev/null 2>&1 || { echo '{}' | _st_save; error "Garage did not start: journalctl -u cipi-storage"; exit 1; }
    fi
    local i; for i in $(seq 1 40); do _st_api GET /v2/GetClusterHealth >/dev/null 2>&1 && break; sleep 0.5; done
    _st_api GET /v2/GetClusterHealth >/dev/null 2>&1 || { echo '{}' | _st_save; error "Garage does not answer on ${STORAGE_ADMIN} — nothing is left configured"; exit 1; }
    # One node holds everything: give it the whole of the layout, once.
    if [[ -z "${STORAGE_NO_LAYOUT:-}" ]]; then
        local node; node=$(_st_api GET /v2/GetClusterStatus | jq -r '.nodes[0].id // empty')
        if [[ -n "$node" && "$(_st_api GET /v2/GetClusterStatus | jq -r '.nodes[0].role // empty')" == "" ]]; then
            "$STORAGE_BIN" -c "${STORAGE_ETC}/garage.toml" layout assign -z cipi -c 1G "$node" >/dev/null 2>&1 && "$STORAGE_BIN" -c "${STORAGE_ETC}/garage.toml" layout apply --version 1 >/dev/null 2>&1 \
                || warn "The storage layout could not be applied: ${STORAGE_BIN} -c ${STORAGE_ETC}/garage.toml status"
        fi
    fi
    local key; key=$(_st_api POST /v2/CreateKey "$(jq -nc --arg n "$STORAGE_SYSTEM_KEY" '{name: $n}')") || { error "Garage runs, and its first key could not be made"; exit 1; }
    _st_state | jq -c --arg id "$(jq -r '.accessKeyId' <<< "$key")" --arg sec "$(jq -r '.secretAccessKey' <<< "$key")" '.system_key = {id: $id, secret: $sec}' | _st_save
    log_action "STORAGE: installed (Garage ${STORAGE_VERSION}, ${data})"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi Storage installed on $(hostname)" "S3 object storage (Garage ${STORAGE_VERSION}) was installed.\n\nData: ${data}\nServer: $(hostname)" storage_config || true
    success "Cipi Storage is ready: S3 on ${STORAGE_S3}, for the apps of this server"
    echo -e "  ${DIM}cipi storage bucket create media — then cipi storage link media <app>${NC}"
}

_st_bucket_cmd() {
    _st_need; local act="${1:-list}"; [[ "$act" == --* ]] && act=list || { shift || true; }
    local name="${1:-}" id
    case "$act" in
        list|ls) local j; j=$(storage_status_json); if _st_is_json "$@"; then jq '{buckets: .buckets, totals: .totals}' <<< "$j"; else _st_status; fi ;;
        create)
            unset ARG_quota ARG_max_objects 2>/dev/null || true; parse_args "$@"
            _st_bucket_ok "$name" || { error "A bucket's name: 3 to 63 lower-case letters, digits, - and . — cipi storage bucket create media"; exit 1; }
            local q=null mo=null
            [[ -z "${ARG_quota:-}" ]] || q=$(_st_bytes "$ARG_quota") || { error "--quota is a size: 500M, 5G, 1T"; exit 1; }
            [[ -z "${ARG_max_objects:-}" ]] || { [[ "$ARG_max_objects" =~ ^[1-9][0-9]{0,11}$ ]] && mo="$ARG_max_objects"; } || { error "--max-objects is a number"; exit 1; }
            _st_bucket "$name" >/dev/null 2>&1 && { error "There is a bucket '${name}' already"; exit 1; }
            id=$(_st_api POST /v2/CreateBucket "$(jq -nc --arg n "$name" '{globalAlias: $n}')" | jq -r '.id // empty') || true
            [[ -n "$id" ]] || { error "The bucket could not be made"; exit 1; }
            _st_own "$id" || true
            [[ "$q" == null && "$mo" == null ]] || _st_api POST "/v2/UpdateBucket?id=${id}" "$(jq -nc --argjson q "$q" --argjson m "$mo" '{quotas: {maxSize: $q, maxObjects: $m}}')" >/dev/null || warn "The bucket is made, without its quota: cipi storage bucket quota ${name} …"
            log_action "STORAGE: bucket ${name} created"
            success "Bucket '${name}' is there$([[ "$q" != null ]] && echo ", ${ARG_quota} at most" || true) — private: no key reaches it yet"
            echo -e "  ${DIM}cipi storage link ${name} <app>  ·  cipi storage key create <name> && cipi storage allow ${name} <name>${NC}" ;;
        show)
            _st_bucket_ok "$name" || { error "cipi storage bucket show <name>"; exit 1; }
            local j; j=$(storage_bucket_json "$name") || { error "No bucket '${name}'"; exit 1; }
            if _st_is_json "$@"; then jq . <<< "$j"; return 0; fi
            echo -e "\n${BOLD}${name}${NC}"
            printf "  %-10s %s\n" "Holds" "$(jq -r '"\(.objects) object(s), "' <<< "$j")$(numfmt --to=si "$(jq -r '.bytes' <<< "$j")" 2>/dev/null)" "Quota" "$(jq -r 'if .quota.bytes or .quota.objects then ((.quota.bytes // "-") | tostring) + " bytes, " + ((.quota.objects // "-") | tostring) + " objects" else "none" end' <<< "$j")" \
                "Public" "$(jq -r 'if .public then "read by anyone" + (if .domain then ", on https://" + .domain else "" end) else "no" end' <<< "$j")" "Apps" "$(jq -r 'if (.apps | length) == 0 then "none" else (.apps | join(" ")) end' <<< "$j")" \
                "Keys" "$(jq -r 'if (.keys | length) == 0 then "none" else ([.keys[] | .name + " (" + .scope + ")"] | join(", ")) end' <<< "$j")" \
                "Lifecycle" "$(jq -r '[(if .lifecycle.expire_days then "objects" + (if .lifecycle.expire_prefix != "" then " under " + .lifecycle.expire_prefix else "" end) + " deleted after " + (.lifecycle.expire_days | tostring) + " days" else empty end), (if .lifecycle.abort_days then "unfinished uploads after " + (.lifecycle.abort_days | tostring) else empty end)] | if length == 0 then "none" else join("; ") end' <<< "$j")" \
                "CORS" "$(jq -r 'if (.cors | length) == 0 then "none" else (.cors | join(" ")) end' <<< "$j")"; echo "" ;;
        quota)
            id=$(_st_bucket_id "$name") || true; [[ -n "$id" ]] || { error "No bucket '${name}'"; exit 1; }
            unset ARG_max_objects 2>/dev/null || true; parse_args "$@"
            local q mo=null; q=$(_st_bytes "${2:-}") || { error "cipi storage bucket quota ${name} 5G  (500M, 1T, none) [--max-objects=<n|none>]"; exit 1; }
            [[ -z "${ARG_max_objects:-}" || "$ARG_max_objects" == none ]] || { [[ "$ARG_max_objects" =~ ^[1-9][0-9]{0,11}$ ]] && mo="$ARG_max_objects"; } || { error "--max-objects is a number, or none"; exit 1; }
            _st_api POST "/v2/UpdateBucket?id=${id}" "$(jq -nc --argjson q "$q" --argjson m "$mo" '{quotas: {maxSize: $q, maxObjects: $m}}')" >/dev/null || { error "Garage refused the quota"; exit 1; }
            log_action "STORAGE: bucket ${name} quota ${2}"; success "'${name}': $([[ "$q" == null ]] && echo "no size limit" || echo "${2} at most")$([[ "$mo" != null ]] && echo ", ${mo} objects" || true)" ;;
        delete|rm|remove)
            id=$(_st_bucket_id "$name") || true; [[ -n "$id" ]] || { error "No bucket '${name}'"; exit 1; }
            [[ " $* " == *" --yes "* ]] || { [[ -t 0 ]] && confirm "Delete bucket '${name}'? It has to be empty."; } || { [[ -t 0 ]] && { info "Left as it is"; return 0; }; error "Deletes bucket '${name}': --yes to go ahead"; exit 1; }
            _st_api POST "/v2/DeleteBucket?id=${id}" >/dev/null || { error "'${name}' is not empty: Garage deletes a bucket only when nothing is in it (aws s3 rm s3://${name} --recursive, with a key that may)"; exit 1; }
            _st_public_off "$name" quiet || true
            _st_state | jq -c --arg b "$name" '.links |= with_entries(.value |= del(.[$b])) | del(.public[$b])' | _st_save
            log_action "STORAGE: bucket ${name} deleted"; success "Bucket '${name}' is deleted" ;;
        *) error "Use: cipi storage bucket create <name> [--quota=5G] | delete <name> | list | show <name> | quota <name> <size|none>"; exit 1 ;;
    esac
}

_st_key_cmd() {
    _st_need; local act="${1:-list}"; [[ "$act" == --* ]] && act=list || { shift || true; }
    local name="${1:-}" id k
    case "$act" in
        list|ls)
            local j='[]'; while IFS=$'\t' read -r id name; do [[ -n "$id" && "$name" != "$STORAGE_SYSTEM_KEY" ]] && j=$(jq -c --argjson k "$(_st_api GET "/v2/GetKeyInfo?id=${id}" | jq -c '{id: .accessKeyId, name, buckets: [.buckets[]? | {name: (.globalAliases[0] // .id), scope: (.permissions | if .owner then "full" elif .read and .write then "read-write" elif .read then "read" elif .write then "write" else "none" end)} | select(.scope != "none")]}')" '. + [$k]' <<< "$j"); done < <(_st_api GET /v2/ListKeys | jq -r '.[] | [.id, .name] | @tsv')
            if _st_is_json "$@"; then jq -n --argjson k "$j" '{keys: $k}'; return 0; fi
            echo ""; printf "  %-28s %-24s %s\n" "KEY" "NAME" "BUCKETS"; jq -r '.[] | [.id, .name, ([.buckets[] | .name + ":" + .scope] | join(" "))] | @tsv' <<< "$j" | while IFS=$'\t' read -r a b c; do printf "  %-28s %-24s %s\n" "$a" "$b" "${c:--}"; done; echo "" ;;
        create)
            _st_keyname_ok "$name" && [[ "$name" != "$STORAGE_SYSTEM_KEY" ]] || { error "A key's name: lower-case letters, digits, . _ - — cipi storage key create uploads"; exit 1; }
            [[ -z "$(_st_key_id "$name")" ]] || { error "There is a key named '${name}' already"; exit 1; }
            k=$(_st_api POST /v2/CreateKey "$(jq -nc --arg n "$name" '{name: $n}')") || { error "The key could not be made"; exit 1; }
            log_action "STORAGE: key ${name} created ($(jq -r '.accessKeyId' <<< "$k"))"
            if _st_is_json "$@"; then jq '{id: .accessKeyId, name, secret: .secretAccessKey}' <<< "$k"; return 0; fi
            success "Key '${name}' is made — it reaches no bucket until allowed: cipi storage allow <bucket> ${name}"
            echo -e "  Access key: ${CYAN}$(jq -r '.accessKeyId' <<< "$k")${NC}  Secret: ${CYAN}$(jq -r '.secretAccessKey' <<< "$k")${NC}\n  ${YELLOW}Save the secret.${NC} ${DIM}(root reads it again: cipi storage key show ${name} --secret)${NC}" ;;
        show)
            id=$(_st_key_id "$name") || true; [[ -n "$id" && "$name" != "$STORAGE_SYSTEM_KEY" ]] || { error "No key '${name}'"; exit 1; }
            local sec=false; [[ " $* " == *" --secret "* ]] && sec=true
            # A key's secret is for root at the shell: the panel shows it once, when the key is made.
            [[ "$sec" == true && "${SUDO_USER:-}" == "www-data" ]] && { error "A key's secret is shown when it is made; later it is read at the server's shell"; exit 1; }
            k=$(_st_api GET "/v2/GetKeyInfo?id=${id}&showSecretKey=${sec}") || { error "No key '${name}'"; exit 1; }
            jq --argjson sec "$sec" '{id: .accessKeyId, name, secret: (if $sec then .secretAccessKey else null end), buckets: [.buckets[]? | {name: (.globalAliases[0] // .id), scope: (.permissions | if .owner then "full" elif .read and .write then "read-write" elif .read then "read" elif .write then "write" else "none" end)} | select(.scope != "none")]}' <<< "$k" ;;
        delete|rm|remove)
            id=$(_st_key_id "$name") || true; [[ -n "$id" && "$name" != "$STORAGE_SYSTEM_KEY" ]] || { error "No key '${name}'"; exit 1; }
            [[ " $* " == *" --yes "* ]] || { [[ -t 0 ]] && confirm "Delete key '${name}'? Whatever uses it stops reaching the storage."; } || { [[ -t 0 ]] && { info "Left as it is"; return 0; }; error "Deletes key '${name}': --yes to go ahead"; exit 1; }
            _st_api POST "/v2/DeleteKey?id=${id}" >/dev/null || { error "The key could not be deleted"; exit 1; }
            log_action "STORAGE: key ${name} deleted"; success "Key '${name}' is deleted: it opens nothing any more" ;;
        *) error "Use: cipi storage key create <name> | delete <key> | list | show <key> [--secret]"; exit 1 ;;
    esac
}

_st_allow() {   # allow|deny <bucket> <key> [--scope=]
    _st_need; local verb="$1" b="${2:-}" k="${3:-}" bid kid; shift 3 2>/dev/null || true
    unset ARG_scope 2>/dev/null || true; parse_args "$@"
    bid=$(_st_bucket_id "$b") || true; [[ -n "$bid" ]] || { error "No bucket '${b}'"; exit 1; }
    kid=$(_st_key_id "$k") || true; [[ -n "$kid" && "$k" != "$STORAGE_SYSTEM_KEY" ]] || { error "No key '${k}' — cipi storage key list"; exit 1; }
    if [[ "$verb" == deny ]]; then
        _st_api POST /v2/DenyBucketKey "$(jq -nc --arg b "$bid" --arg k "$kid" '{bucketId: $b, accessKeyId: $k, permissions: {read: true, write: true, owner: true}}')" >/dev/null || { error "Garage refused"; exit 1; }
        log_action "STORAGE: key ${k} denied on ${b}"; success "Key '${k}' no longer reaches '${b}'"; return 0
    fi
    local scope="${ARG_scope:-read-write}"
    _st_scope_perms "$scope" >/dev/null || { error "--scope is read, write, read-write or full (full also changes the bucket's own settings)"; exit 1; }
    _st_grant "$bid" "$kid" "$scope" || { error "Garage refused"; exit 1; }
    log_action "STORAGE: key ${k} allowed on ${b} (${scope})"; success "Key '${k}' on '${b}': ${scope}"
}

_st_env_file() { echo "${STORAGE_HOME_ROOT}/${1}/shared/.env"; }
_st_env_strip() { sed "/^# >>> cipi storage: ${1} >>>\$/,/^# <<< cipi storage: ${1} <<<\$/d"; }   # <bucket>, the .env on stdin

_st_link() {
    _st_need; local b="${1:-}" app="${2:-}" bid kid k keyname f cur new; shift 2 2>/dev/null || true
    unset ARG_scope ARG_no_env 2>/dev/null || true; parse_args "$@"
    bid=$(_st_bucket_id "$b") || true; [[ -n "$bid" ]] || { error "No bucket '${b}'"; exit 1; }
    [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] && app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    local scope="${ARG_scope:-read-write}"; _st_scope_perms "$scope" >/dev/null && [[ "$scope" != full ]] || { error "--scope is read, write or read-write: an app does not own a bucket it shares"; exit 1; }
    # One key for an app, on every bucket it is linked to: taking it back is one command.
    keyname="app-${app}"; kid=$(_st_key_id "$keyname") || true
    if [[ -z "$kid" ]]; then k=$(_st_api POST /v2/CreateKey "$(jq -nc --arg n "$keyname" '{name: $n}')") || { error "The app's key could not be made"; exit 1; }; kid=$(jq -r '.accessKeyId' <<< "$k"); fi
    _st_grant "$bid" "$kid" "$scope" || { error "Garage refused"; exit 1; }
    k=$(_st_api GET "/v2/GetKeyInfo?id=${kid}&showSecretKey=true") || { error "The app's key could not be read"; exit 1; }
    _st_state | jq -c --arg a "$app" --arg b "$b" --arg s "$scope" '.links[$a] = ((.links[$a] // {}) + {($b): $s})' | _st_save
    local lines; lines=$(printf '%s\n' "AWS_ACCESS_KEY_ID=${kid}" "AWS_SECRET_ACCESS_KEY=$(jq -r '.secretAccessKey' <<< "$k")" "AWS_DEFAULT_REGION=${STORAGE_REGION}" "AWS_BUCKET=${b}" "AWS_ENDPOINT=${STORAGE_S3}" "AWS_USE_PATH_STYLE_ENDPOINT=true")
    log_action "STORAGE: ${b} linked to ${app} (${scope})"
    success "'${app}' reaches bucket '${b}' (${scope}) with a key of its own"
    f=$(_st_env_file "$app")
    cur=$(app_read "$app" "$f" 2>/dev/null) || cur=""
    if [[ "${ARG_no_env:-}" == true || -z "$cur" ]]; then
        echo "  For its environment:"; sed 's/^/    /' <<< "$lines"; return 0
    fi
    # Its .env names AWS_* of its own already (another bucket, AWS itself): Cipi does not choose between the two.
    if _st_env_strip "$b" <<< "$cur" | grep -qE '^(AWS_ACCESS_KEY_ID|AWS_BUCKET)='; then
        warn "Its .env sets AWS_* already, outside what Cipi wrote for '${b}': left as it is. A second disk needs names of its own — these are the values:"
        sed 's/^/    /' <<< "$lines"; return 0
    fi
    new=$( { _st_env_strip "$b" <<< "$cur"; printf '%s\n' "# >>> cipi storage: ${b} >>>" "$lines" "# <<< cipi storage: ${b} <<<"; } )
    printf '%s\n' "$new" | app_write "$app" "$f" 600 || { warn "Its .env could not be written: these are the values"; sed 's/^/    /' <<< "$lines"; return 0; }
    echo -e "  ${DIM}Written between two marker lines of ${f}. Laravel: FILESYSTEM_DISK=s3, then php artisan config:clear (or a deploy).${NC}"
}

_st_unlink() {
    _st_need; local b="${1:-}" app="${2:-}" bid kid f cur
    bid=$(_st_bucket_id "$b") || true; [[ -n "$bid" ]] || { error "No bucket '${b}'"; exit 1; }
    [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] || { error "cipi storage unlink <bucket> <app>"; exit 1; }
    kid=$(_st_key_id "app-${app}") || true
    [[ -n "$kid" ]] && { _st_api POST /v2/DenyBucketKey "$(jq -nc --arg b "$bid" --arg k "$kid" '{bucketId: $b, accessKeyId: $k, permissions: {read: true, write: true, owner: true}}')" >/dev/null || true; }
    _st_state | jq -c --arg a "$app" --arg b "$b" '.links[$a] |= (. // {} | del(.[$b])) | .links |= with_entries(select(.value != {}))' | _st_save
    # Its key, when it reaches no bucket any more, goes too.
    [[ -n "$kid" && "$(_st_state | jq -r --arg a "$app" '.links[$a] // {} | length')" == 0 ]] && { _st_api POST "/v2/DeleteKey?id=${kid}" >/dev/null || true; }
    f=$(_st_env_file "$app"); cur=$(app_read "$app" "$f" 2>/dev/null) || cur=""
    [[ -n "$cur" ]] && grep -q "^# >>> cipi storage: ${b} >>>\$" <<< "$cur" && { _st_env_strip "$b" <<< "$cur" | app_write "$app" "$f" 600 || true; }
    log_action "STORAGE: ${b} unlinked from ${app}"; success "'${app}' no longer reaches bucket '${b}' — the other apps on it are untouched"
}

# An app that is deleted: its key goes, its links with it. The buckets stay: other apps may share them.
storage_remove_app() {
    [[ "${1:-}" =~ ^[a-z][a-z0-9]{2,31}$ ]] && storage_installed || return 0
    local kid; kid=$(_st_key_id "app-${1}" 2>/dev/null) || true
    [[ -n "$kid" ]] && { _st_api POST "/v2/DeleteKey?id=${kid}" >/dev/null 2>&1 || true; }
    _st_state | jq -c --arg a "$1" 'del(.links[$a])' | _st_save
}

_st_lifecycle() {
    _st_need; local b="${1:-}" rules='[]'; shift || true
    _st_bucket_id "$b" >/dev/null 2>&1 && [[ -n "$(_st_bucket_id "$b")" ]] || { error "No bucket '${b}'"; exit 1; }
    unset ARG_expire_days ARG_prefix ARG_abort_days 2>/dev/null || true; parse_args "$@"
    if [[ "${1:-}" != off ]]; then
        [[ -n "${ARG_expire_days:-}${ARG_abort_days:-}" ]] || { error "cipi storage lifecycle ${b} --expire-days=30 [--prefix=tmp/] [--abort-days=7]  — or off"; exit 1; }
        if [[ -n "${ARG_expire_days:-}" ]]; then
            [[ "$ARG_expire_days" =~ ^[1-9][0-9]{0,4}$ ]] || { error "--expire-days is a number of days"; exit 1; }
            [[ "${ARG_prefix:-}" =~ ^[A-Za-z0-9._/-]{0,200}$ ]] || { error "--prefix is the start of the objects' names: tmp/, exports/2026"; exit 1; }
            rules=$(jq -c --argjson d "$ARG_expire_days" --arg p "${ARG_prefix:-}" '. + [{ID: "cipi-expire", Status: "Enabled", Filter: {Prefix: $p}, Expiration: {Days: $d}}]' <<< "$rules")
        fi
        if [[ -n "${ARG_abort_days:-}" ]]; then
            [[ "$ARG_abort_days" =~ ^[1-9][0-9]{0,3}$ ]] || { error "--abort-days is a number of days"; exit 1; }
            rules=$(jq -c --argjson d "$ARG_abort_days" '. + [{ID: "cipi-abort-uploads", Status: "Enabled", Filter: {Prefix: ""}, AbortIncompleteMultipartUpload: {DaysAfterInitiation: $d}}]' <<< "$rules")
        fi
    fi
    if [[ "$rules" == '[]' ]]; then _st_s3 s3api delete-bucket-lifecycle --bucket "$b" >/dev/null 2>&1 || true; log_action "STORAGE: lifecycle of ${b} off"; success "'${b}' deletes nothing by itself any more"; return 0; fi
    _st_s3 s3api put-bucket-lifecycle-configuration --bucket "$b" --lifecycle-configuration "$(jq -c '{Rules: .}' <<< "$rules")" >/dev/null 2>&1 || { error "Garage refused the rules"; exit 1; }
    log_action "STORAGE: lifecycle of ${b}: $(jq -c . <<< "$rules")"
    success "'${b}': $([[ -n "${ARG_expire_days:-}" ]] && echo "objects${ARG_prefix:+ under ${ARG_prefix}} are deleted ${ARG_expire_days} days after they were written" || true)$([[ -n "${ARG_expire_days:-}" && -n "${ARG_abort_days:-}" ]] && echo "; " || true)$([[ -n "${ARG_abort_days:-}" ]] && echo "uploads left unfinished are cleaned after ${ARG_abort_days} days" || true)"
    [[ -n "${ARG_expire_days:-}" ]] && echo -e "  ${DIM}Deleted is deleted: Garage keeps no earlier version of an object.${NC}"
    return 0
}

_st_cors() {
    _st_need; local b="${1:-}" o origins='[]'; shift || true
    [[ -n "$(_st_bucket_id "$b" 2>/dev/null)" ]] || { error "No bucket '${b}'"; exit 1; }
    if [[ "${1:-}" == off ]]; then _st_s3 s3api delete-bucket-cors --bucket "$b" >/dev/null 2>&1 || true; log_action "STORAGE: CORS of ${b} off"; success "'${b}' answers no other site's scripts"; return 0; fi
    (( $# >= 1 )) || { error "cipi storage cors ${b} https://app.example.com [https://…]  — or off"; exit 1; }
    for o in "$@"; do [[ "$o" == --* ]] && continue; [[ "$o" == '*' || "$o" =~ ^https?://[A-Za-z0-9.*-]{1,253}(:[0-9]{1,5})?$ ]] || { error "'${o}' is not an origin: https://app.example.com"; exit 1; }; origins=$(jq -c --arg o "$o" '. + [$o] | unique' <<< "$origins"); done
    _st_s3 s3api put-bucket-cors --bucket "$b" --cors-configuration "$(jq -c '{CORSRules: [{AllowedOrigins: ., AllowedMethods: ["GET", "HEAD", "PUT", "POST", "DELETE"], AllowedHeaders: ["*"], ExposeHeaders: ["ETag"], MaxAgeSeconds: 3600}]}' <<< "$origins")" >/dev/null 2>&1 || { error "Garage refused the rule"; exit 1; }
    log_action "STORAGE: CORS of ${b}: $(jq -r 'join(" ")' <<< "$origins")"; success "'${b}' answers the scripts of $(jq -r 'join(", ")' <<< "$origins") — a browser can upload to it straight from those pages"
}

# ── from outside: nginx in front, a certificate, and nothing more than was asked ──
_st_vhost() {   # <file name> <domain> <upstream host:port> <Host header> <what>
    local f="${STORAGE_SITES}/${1}" cert="/etc/letsencrypt/live/${2}"
    {
        echo "# Written by Cipi (cipi storage): ${5}. Do not edit."
        echo "server {"; echo "    listen 80;"; echo "    server_name ${2};"
        echo "    location /.well-known/acme-challenge/ { root /var/www/html; }"
        if [[ -s "${cert}/fullchain.pem" || -n "${STORAGE_FAKE_CERT:-}" ]]; then
            echo "    location / { return 301 https://\$host\$request_uri; }"; echo "}"; echo "server {"; echo "    listen 443 ssl;"; echo "    server_name ${2};"
            echo "    ssl_certificate ${cert}/fullchain.pem;"; echo "    ssl_certificate_key ${cert}/privkey.pem;"
        fi
        echo "    client_max_body_size 0;"
        echo "    location / {"; echo "        proxy_pass http://${3};"; echo "        proxy_http_version 1.1;"; echo "        proxy_set_header Host ${4};"
        echo "        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;"; echo "        proxy_set_header X-Forwarded-Proto \$scheme;"; echo "        proxy_request_buffering off;"; echo "        proxy_buffering off;"; echo "    }"; echo "}"
    } > "$f"
    ln -sf "$f" "${STORAGE_ENABLED}/${1}"
}
_st_nginx_reload() { [[ -n "${STORAGE_NO_NGINX:-}" ]] && return 0; nginx -t >/dev/null 2>&1 && { systemctl reload nginx >/dev/null 2>&1 || nginx -s reload >/dev/null 2>&1 || true; }; }
_st_cert() {   # <domain> — 0 when there is one after this
    [[ -s "/etc/letsencrypt/live/${1}/fullchain.pem" || -n "${STORAGE_FAKE_CERT:-}" ]] && return 0
    command -v certbot >/dev/null 2>&1 && [[ -z "${STORAGE_NO_NGINX:-}" ]] || return 1
    local -a ca=(); declare -f certbot_ca_args >/dev/null 2>&1 && mapfile -t ca < <(certbot_ca_args)
    certbot certonly --nginx -d "$1" "${ca[@]}" --cert-name "$1" --non-interactive --agree-tos --register-unsafely-without-email >/dev/null 2>&1
}
_st_domain_ok() { [[ "${1:-}" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$ && ${#1} -le 253 ]]; }
_st_domain_free() {   # <domain> — not an app's, not another vhost's
    local d="$1"
    [[ "$(vault_read apps.json 2>/dev/null | jq -r --arg d "$d" '[.[] | select(.domain == $d or ((.aliases // []) | index($d)))] | length' 2>/dev/null || echo 0)" == 0 ]] || return 1
    ! grep -rlsE "server_name[^;]*[[:space:]]${d//./\\.}[[:space:];]" "$STORAGE_SITES" 2>/dev/null | grep -qv "/cipi-storage-"
}
_st_expose() {   # <file> <domain> <upstream> <host header> <what> — written, tested, with a certificate when one can be had
    _st_vhost "$1" "$2" "$3" "$4" "$5"
    if [[ -z "${STORAGE_NO_NGINX:-}" ]] && ! nginx -t >/dev/null 2>&1; then rm -f "${STORAGE_SITES}/${1}" "${STORAGE_ENABLED}/${1}"; return 1; fi
    _st_nginx_reload
    if _st_cert "$2"; then _st_vhost "$1" "$2" "$3" "$4" "$5"; _st_nginx_reload; return 0; fi
    return 2
}

_st_public_off() {   # <bucket> [quiet]
    local b="$1" id; id=$(_st_bucket_id "$b" 2>/dev/null) || true
    [[ -n "$id" ]] && { _st_api POST "/v2/UpdateBucket?id=${id}" '{"websiteAccess": {"enabled": false}}' >/dev/null 2>&1 || true; }
    rm -f "${STORAGE_SITES}/cipi-storage-pub-${b}" "${STORAGE_ENABLED}/cipi-storage-pub-${b}"; _st_nginx_reload || true
    _st_state | jq -c --arg b "$b" 'del(.public[$b])' | _st_save
    [[ "${2:-}" == quiet ]] || { log_action "STORAGE: bucket ${b} private"; success "'${b}' is private again: only its keys read it"; }
}

_st_public() {
    _st_need; local b="${1:-}" act="${2:-}" id d rc=0; shift 2 2>/dev/null || true
    unset ARG_domain 2>/dev/null || true; parse_args "$@"
    id=$(_st_bucket_id "$b") || true; [[ -n "$id" ]] || { error "No bucket '${b}'"; exit 1; }
    case "$act" in
        off) _st_public_off "$b" ;;
        on)
            d="${ARG_domain:-}"; d="${d,,}"
            _st_domain_ok "$d" || { error "On which domain? cipi storage public ${b} on --domain=media.example.com  (a name that points to this server)"; exit 1; }
            _st_domain_free "$d" || { error "'${d}' is an app's domain, or another site's, on this server"; exit 1; }
            _st_api POST "/v2/UpdateBucket?id=${id}" '{"websiteAccess": {"enabled": true, "indexDocument": "index.html"}}' >/dev/null || { error "Garage refused"; exit 1; }
            _st_expose "cipi-storage-pub-${b}" "$d" "$STORAGE_WEB" "${b}.web.cipi.internal" "bucket ${b}, read by anyone" || rc=$?
            if [[ "$rc" == 1 ]]; then _st_api POST "/v2/UpdateBucket?id=${id}" '{"websiteAccess": {"enabled": false}}' >/dev/null 2>&1 || true; error "nginx refused the site — '${b}' is private as before"; exit 1; fi
            _st_state | jq -c --arg b "$b" --arg d "$d" '.public[$b] = {domain: $d}' | _st_save
            log_action "STORAGE: bucket ${b} public on ${d}"
            declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi Storage: bucket ${b} is public on $(hostname)" "Anyone can read the objects of bucket '${b}' at ${d}.\n\nServer: $(hostname)" storage_config || true
            success "Anyone can read '${b}' at http$([[ "$rc" == 0 ]] && echo s || true)://${d}/<object> — reading only: writing still takes a key"
            [[ "$rc" == 2 ]] && warn "No certificate yet (${d} has to point to this server): run the command again once it does"
            return 0 ;;
        *) error "cipi storage public ${b} on --domain=<domain> | off"; exit 1 ;;
    esac
}

_st_endpoint() {
    _st_need; local d="${1:-}" rc=0; d="${d,,}"
    if [[ "$d" == off ]]; then
        rm -f "${STORAGE_SITES}/cipi-storage-s3" "${STORAGE_ENABLED}/cipi-storage-s3"; _st_nginx_reload || true
        _st_state | jq -c 'del(.endpoint)' | _st_save; log_action "STORAGE: endpoint off"; success "The S3 API answers this server only"; return 0
    fi
    _st_domain_ok "$d" || { error "cipi storage endpoint s3.example.com  (a name that points to this server) — or off"; exit 1; }
    _st_domain_free "$d" || { error "'${d}' is an app's domain, or another site's, on this server"; exit 1; }
    _st_expose cipi-storage-s3 "$d" "${STORAGE_S3#http://}" '$host' "the S3 API" || rc=$?
    [[ "$rc" != 1 ]] || { error "nginx refused the site — nothing changed"; exit 1; }
    _st_state | jq -c --arg d "$d" '.endpoint = $d' | _st_save
    log_action "STORAGE: endpoint ${d}"
    declare -f cipi_notify >/dev/null 2>&1 && cipi_notify "Cipi Storage: the S3 API is reachable at ${d}" "The S3 API of this server answers at ${d}. A key is asked, as always.\n\nServer: $(hostname)" storage_config || true
    success "The S3 API answers at http$([[ "$rc" == 0 ]] && echo s || true)://${d} — endpoint for other servers, path-style, region ${STORAGE_REGION}. A key is asked, as always."
    [[ "$rc" == 2 ]] && warn "No certificate yet (${d} has to point to this server): run the command again once it does"
    return 0
}

# ── a bucket as one file, and back: what a backup keeps ──
storage_export_bucket() {   # <bucket> <file.tar.gz> — 0, or 1 with the reason on stderr
    local b="$1" out="$2" tmp need free
    need=$(_st_bucket "$b" 2>/dev/null | jq -r '.bytes // 0') || need=0
    tmp=$(mktemp -d "$(dirname "$out")/.cipi-storage-XXXXXX") || { echo "no temporary folder beside ${out}" >&2; return 1; }
    free=$(df -PB1 "$tmp" 2>/dev/null | awk 'NR == 2 { print $4 }'); free="${free:-0}"
    if (( need * 2 + 104857600 > free )); then rmdir "$tmp"; echo "not enough room: the bucket is $(numfmt --to=si "$need" 2>/dev/null || echo "$need"), and a copy and its archive are made beside ${out}" >&2; return 1; fi
    if ! _st_s3 s3 sync "s3://${b}" "${tmp}/objects" --only-show-errors >/dev/null 2>"${tmp}/err"; then head -c 300 "${tmp}/err" >&2; rm -rf "${tmp:?}"; return 1; fi
    mkdir -p "${tmp}/objects"
    storage_bucket_json "$b" 2>/dev/null | jq '{name, quota, lifecycle, cors, public, domain}' > "${tmp}/bucket.json" 2>/dev/null || echo '{}' > "${tmp}/bucket.json"
    tar -czf "$out" -C "$tmp" bucket.json objects 2>/dev/null || { rm -rf "${tmp:?}"; rm -f "$out"; echo "the archive could not be written" >&2; return 1; }
    rm -rf "${tmp:?}"
}

_st_export() {
    _st_need; local b="${1:-}" out="${2:-}"
    [[ -n "$(_st_bucket_id "$b" 2>/dev/null)" ]] || { error "No bucket '${b}'"; exit 1; }
    [[ "$out" == /*.tar.gz && -d "$(dirname "$out")" && "$out" != *..* ]] || { error "cipi storage export ${b} /path/to/${b}.tar.gz  (a folder that exists)"; exit 1; }
    [[ "${SUDO_USER:-}" != "www-data" ]] || { error "A bucket is exported to a file of this server at the server's shell; from the panel, a backup profile does it"; exit 1; }
    local why; why=$(storage_export_bucket "$b" "$out" 2>&1) || { error "'${b}' was not exported: ${why}"; exit 1; }
    chmod 600 "$out"; log_action "STORAGE: bucket ${b} exported to ${out}"
    success "'${b}' is in ${out} ($(numfmt --to=si "$(stat -c %s "$out")" 2>/dev/null)): its objects, and its settings beside them"
}

_st_import() {
    _st_need; local b="${1:-}" in="${2:-}" tmp
    [[ -n "$(_st_bucket_id "$b" 2>/dev/null)" ]] || { error "No bucket '${b}': cipi storage bucket create ${b} first"; exit 1; }
    [[ -f "$in" && "$in" == /* ]] || { error "cipi storage import ${b} /path/to/archive.tar.gz"; exit 1; }
    [[ "${SUDO_USER:-}" != "www-data" ]] || { error "A bucket is imported from a file of this server at the server's shell"; exit 1; }
    # Only what an export holds — objects/ and bucket.json — and no name that leaves the folder.
    tar -tzf "$in" 2>/dev/null | grep -qvE '^(bucket\.json|objects(/.*)?)$' && { error "${in} is not an export of a bucket (cipi storage export)"; exit 1; }
    tar -tzf "$in" 2>/dev/null | grep -qE '(^|/)\.\.(/|$)' && { error "${in} holds names that leave its folder: not imported"; exit 1; }
    tmp=$(mktemp -d) || exit 1
    tar -xzf "$in" -C "$tmp" --no-same-owner 2>/dev/null || { rm -rf "${tmp:?}"; error "The archive could not be read"; exit 1; }
    mkdir -p "${tmp}/objects"
    _st_s3 s3 sync "${tmp}/objects" "s3://${b}" --only-show-errors >/dev/null 2>&1 || { rm -rf "${tmp:?}"; error "The objects could not be written to '${b}' (its quota?)"; exit 1; }
    local n; n=$(find "${tmp}/objects" -type f | wc -l); rm -rf "${tmp:?}"
    log_action "STORAGE: ${in} imported into ${b}"; success "${n} object(s) written to '${b}' — what was there under other names is untouched"
}

_st_uninstall() {
    _st_need; unset ARG_purge ARG_yes 2>/dev/null || true; parse_args "$@"
    [[ "${ARG_yes:-}" == true ]] || { [[ -t 0 ]] && confirm "Remove Cipi Storage$([[ "${ARG_purge:-}" == true ]] && echo ", and delete every bucket and object" || echo " (the data stays on disk)")?"; } || { [[ -t 0 ]] && { info "Left as it is"; return 0; }; error "Removes Cipi Storage$([[ "${ARG_purge:-}" == true ]] && echo " and deletes every object" || true): --yes to go ahead"; exit 1; }
    local data f; data=$(_st_state | jq -r '.data // ""')
    for f in "${STORAGE_SITES}"/cipi-storage-*; do [[ -e "$f" ]] && rm -f "$f" "${STORAGE_ENABLED}/$(basename "$f")"; done; _st_nginx_reload || true
    [[ -z "${STORAGE_NO_SERVICE:-}" ]] && { systemctl disable --now cipi-storage >/dev/null 2>&1 || true; rm -f "$STORAGE_UNIT"; systemctl daemon-reload >/dev/null 2>&1 || true; }
    rm -rf "${STORAGE_ETC:?}"; [[ -z "${STORAGE_NO_DOWNLOAD:-}" ]] && rm -f "$STORAGE_BIN"
    if [[ "${ARG_purge:-}" == true && "$data" =~ ^/[A-Za-z0-9._/-]{4,}$ && -d "${data}/meta" ]]; then rm -rf "${data:?}/meta" "${data:?}/data"; rmdir "$data" 2>/dev/null || true; fi
    echo '{}' | _st_save
    log_action "STORAGE: uninstalled$([[ "${ARG_purge:-}" == true ]] && echo ", data deleted" || true)"
    success "Cipi Storage is removed$([[ "${ARG_purge:-}" == true ]] && echo ", and its data deleted" || echo " — its data stays in ${data} (install again finds nothing of it: it is Garage's own format, kept for you to move)")"
}

storage_command() {
    local sub="${1:-status}"; [[ "$sub" == --* ]] && sub=status || { shift || true; }
    case "$sub" in
        status) _st_status "$@" ;;
        install) _st_install "$@" ;;
        bucket|buckets) _st_bucket_cmd "$@" ;;
        key|keys) _st_key_cmd "$@" ;;
        allow|deny) _st_allow "$sub" "$@" ;;
        link) _st_link "$@" ;;
        unlink) _st_unlink "$@" ;;
        lifecycle) _st_lifecycle "$@" ;;
        cors) _st_cors "$@" ;;
        public) _st_public "$@" ;;
        endpoint) _st_endpoint "$@" ;;
        export) _st_export "$@" ;;
        import) _st_import "$@" ;;
        uninstall) _st_uninstall "$@" ;;
        *) error "Use: cipi storage [status] | install | bucket … | key … | allow|deny <bucket> <key> | link|unlink <bucket> <app> | lifecycle <bucket> … | cors <bucket> … | public <bucket> on|off | endpoint <domain>|off | export|import <bucket> <file> | uninstall"; exit 1 ;;
    esac
}
