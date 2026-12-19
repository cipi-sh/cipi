#!/bin/bash
# Cipi 6.0.0 — Cipi Storage (cipi storage): S3 object storage beside the apps,
# and its buckets in a backup profile.
# Garage is a stand-in here (tests/fixtures/garage-admin-stub.py, written to
# its published admin API v2) and so is the aws command
# (tests/fixtures/aws-s3-stub.sh); storage.sh, backup.sh's selection and
# common.sh are real. With an nginx installed, the sites it writes are read
# by nginx -t.
# Run from repo root: bash tests/verify-storage.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
STUBPID=""
trap '[[ "$STUBPID" =~ ^[0-9]+$ ]] && kill "$STUBPID" 2>/dev/null; rm -rf "${TMP:?}"' EXIT
echo "=== Cipi Storage: cipi storage ==="
command -v jq >/dev/null 2>&1 && command -v curl >/dev/null 2>&1 || { echo "  (jq or curl not installed)"; exit 1; }
for f in storage.sh backup.sh app.sh completion.sh cipi-api-sudoers.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done

S="${TMP}/s"; mkdir -p "$S/cfg" "$S/log" "$S/etc" "$S/data" "$S/objects" "$S/sites" "$S/enabled" "$S/bin" "$S/home/shop/shared" "$S/home/blog/shared" "$S/home/api/shared" "$S/out"
echo '{"shop":{"domain":"shop.test"},"blog":{"domain":"blog.test","aliases":["www.blog.test"]},"api":{"domain":"api.test"}}' > "$S/cfg/apps.json"
printf '%s\n' "APP_NAME=Shop" "DB_DATABASE=shop" > "$S/home/shop/shared/.env"; printf '%s\n' "APP_NAME=Blog" "AWS_ACCESS_KEY_ID=AKIAREALAWS" "AWS_BUCKET=on-aws" > "$S/home/blog/shared/.env"
install -m 755 "${ROOT}/tests/fixtures/aws-s3-stub.sh" "$S/bin/aws"
PORT=$(( 39000 + RANDOM % 900 )); TOKEN="test-admin-token"
python3 -I "${ROOT}/tests/fixtures/garage-admin-stub.py" "$PORT" "$TOKEN" "$S/garage.json" "$S/objects" >/dev/null 2>&1 &
STUBPID=$!
for _ in $(seq 1 40); do curl -s --noproxy '*' -o /dev/null "http://127.0.0.1:${PORT}/v2/GetClusterHealth" && break; sleep 0.1; done
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' PATH=\"$S/bin:\$PATH\" STORAGE_ETC='$S/etc' STORAGE_DATA='$S/data' STORAGE_ADMIN='http://127.0.0.1:${PORT}' STORAGE_SITES='$S/sites' STORAGE_ENABLED='$S/enabled'" \
    "export STORAGE_HOME_ROOT='$S/home' STORAGE_NO_DOWNLOAD=1 STORAGE_NO_SERVICE=1 STORAGE_NO_LAYOUT=1 STORAGE_NO_NGINX=1 STORAGE_USER=nobody AWS_STUB_OBJECTS='$S/objects' AWS_STUB_LOG='$S/aws.log' STORAGE_TEST_TOKEN='${TOKEN}'" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" "vault_write() { cat > '$S/cfg/'\"\$1\".w && mv -f '$S/cfg/'\"\$1\".w '$S/cfg/'\"\$1\"; }" \
    "app_exists() { jq -e --arg a \"\$1\" 'has(\$a)' '$S/cfg/apps.json' >/dev/null 2>&1; }" "app_read() { cat -- \"\$2\" 2>/dev/null; }" "app_write() { cat > \"\$2\" && chmod \"\${3:-644}\" \"\$2\"; }" \
    "log_action() { echo \"\$*\" >> '$S/actions.log'; }" "cipi_notify() { echo \"\${3:-}|\$1\" >> '$S/notify.log'; }" \
    "source '${LIB}/storage.sh'" \
    '# The install of the test: Garage is the stand-in, and its admin token the one it was started with.' \
    'openssl() { if [[ "$1" == rand && "$2" == -base64 ]]; then echo "$STORAGE_TEST_TOKEN"; else command openssl "$@"; fi; }' \
    '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
H="source '$S/h.sh';"
st() { bash -c "$H storage_command \"\$@\"" _ "$@" 2>&1 < /dev/null; }
stj() { bash -c "$H storage_command \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }
G() { jq -c "$1" "$S/garage.json"; }
# says <text> <command…>: the command's output holds the text (whatever it exits with).
says() { local want="$1" out; shift; out=$(st "$@") || true; [[ "$out" == *"$want"* ]]; }

echo "--- install"
jq -e '.installed == false and .running == false and .buckets == []' <<< "$(stj --json)" >/dev/null && [[ "$(st)" == *"Cipi Storage is not installed"* ]] && pass "status: not installed" || fail "status: $(stj --json)"
o=$(st bucket create media); [[ "$o" == *"Cipi Storage is not installed"* ]] && pass "a bucket before the service: said" || fail "early: $o"
o=$(st install --data=../etc); [[ "$o" == *"--data is a folder of this server"* ]] && pass "install with a path that is not one: refused" || fail "bad data: $o"
o=$(st install)
[[ "$o" == *"Cipi Storage is ready: S3 on http://127.0.0.1:3900"* ]] && grep -qx 'api_bind_addr = "127.0.0.1:3900"' "$S/etc/garage.toml" && grep -qx 'rpc_bind_addr = "127.0.0.1:3901"' "$S/etc/garage.toml" && grep -q "^admin_token = \"${TOKEN}\"" "$S/etc/garage.toml" \
    && ! grep -qE '0\.0\.0\.0|\[::\]' "$S/etc/garage.toml" && [[ "$(stat -c %a "$S/etc/garage.toml")" == 640 ]] && [[ "$(G '[.keys[] | .name]')" == '["cipi-system"]' ]] && jq -e '.system_key.id | startswith("GK")' "$S/cfg/storage.json" >/dev/null \
    && pass "install: Garage's settings — every listener on 127.0.0.1, its tokens in a file its group alone reads — and a key of Cipi's own for backups and rules" || fail "install: $o"
jq -e '.installed and .running and .health == "healthy" and .engine == "garage" and .endpoint == null and .totals.buckets == 0' <<< "$(stj --json)" >/dev/null && pass "status --json: running, reached by this server only" || fail "status: $(stj --json)"

echo "--- buckets, keys, scopes"
for bad in 'Media' 'a' 'me..dia' '-media' 'media --quota=lots' 'media --max-objects=x'; do
    # shellcheck disable=SC2086
    o=$(st bucket create $bad); [[ "$o" == *"[ERROR]"* ]] || fail "taken: bucket create ${bad}: $o"
done; [[ "$(G '.buckets | length')" == 0 ]] && pass "a bucket's name or quota that is none: refused, nothing made" || fail "bad buckets made"
o=$(st bucket create media --quota=5G --max-objects=100000)
[[ "$o" == *"Bucket 'media' is there, 5G at most — private: no key reaches it yet"* && "$(G '[.buckets[] | {alias, quotas}]')" == '[{"alias":"media","quotas":{"maxSize":5000000000,"maxObjects":100000}}]' ]] && pass "bucket create --quota --max-objects" || fail "create: $o / $(G '.buckets')"
o=$(st bucket create media); [[ "$o" == *"There is a bucket 'media' already"* ]] && pass "the same name twice: refused" || fail "dup: $o"
j=$(stj key create uploads --json); KID=$(jq -r '.id' <<< "$j")
jq -e '(.id | test("^GK[0-9a-f]{24}$")) and .name == "uploads" and (.secret | length == 64)' <<< "$j" >/dev/null && ! grep -q "$(jq -r '.secret' <<< "$j")" "$S/actions.log" "$S/cfg/storage.json" && pass "key create: an access key and its secret, shown — and kept in no record of Cipi's" || fail "key: $j"
o=$(st allow media uploads --scope=write); [[ "$o" == *"Key 'uploads' on 'media': write"* && "$(G "[.buckets[] | .perms[\"${KID}\"]]")" == '[{"read":false,"write":true,"owner":false}]' ]] && pass "allow --scope=write: writes, and reads nothing" || fail "allow write: $o"
o=$(st allow media uploads --scope=read); [[ "$(G "[.buckets[] | .perms[\"${KID}\"]]")" == '[{"read":true,"write":false,"owner":false}]' ]] && pass "allow again with another scope: exactly that one — what it had and is not in it is taken away" || fail "allow read: $(G '.buckets')"
says "--scope is read, write, read-write or full" allow media uploads --scope=admin && says "No key 'ghost'" allow media ghost && says "No bucket 'nobucket'" allow nobucket uploads && says "No key 'cipi-system'" allow media cipi-system \
    && pass "a scope, a key or a bucket that is none — and Cipi's own key, which is nobody's to change: refused" || fail "allow refusals"
jq -e '.keys == [{id: "'"$KID"'", name: "uploads", buckets: [{name: "media", scope: "read"}]}]' <<< "$(stj key list --json)" >/dev/null && jq -e '.secret == null and .buckets[0].scope == "read"' <<< "$(stj key show uploads)" >/dev/null \
    && jq -e '.secret | length == 64' <<< "$(stj key show uploads --secret)" >/dev/null && pass "key list and show: the keys and their scope on each bucket, without Cipi's own; the secret only when asked" || fail "key list: $(stj key list --json)"
o=$(SUDO_USER=www-data bash -c "$H storage_command key show uploads --secret" 2>&1) || true; [[ "$o" == *"A key's secret is shown when it is made"* ]] && pass "…and not to the panel: a secret is shown once, when the key is made" || fail "panel secret: $o"
o=$(st deny media uploads); [[ "$o" == *"no longer reaches 'media'"* && "$(G "[.buckets[] | .perms[\"${KID}\"]]")" == '[{"read":false,"write":false,"owner":false}]' ]] && pass "deny: nothing left" || fail "deny: $o"

echo "--- one bucket, several apps"
o=$(st link media shop)
[[ "$o" == *"'shop' reaches bucket 'media' (read-write) with a key of its own"*"Written between two marker lines"* ]] && grep -qx '# >>> cipi storage: media >>>' "$S/home/shop/shared/.env" && grep -qx 'AWS_BUCKET=media' "$S/home/shop/shared/.env" && grep -qx 'AWS_ENDPOINT=http://127.0.0.1:3900' "$S/home/shop/shared/.env" \
    && grep -qx 'AWS_USE_PATH_STYLE_ENDPOINT=true' "$S/home/shop/shared/.env" && grep -qE '^AWS_ACCESS_KEY_ID=GK[0-9a-f]{24}$' "$S/home/shop/shared/.env" && grep -qx 'DB_DATABASE=shop' "$S/home/shop/shared/.env" && [[ "$(stat -c %a "$S/home/shop/shared/.env")" == 600 ]] \
    && pass "link: the app gets a key of its own (app-<app>) on the bucket, and AWS_* between two marker lines of its .env — the rest of the file as it was" || fail "link: $o / $(cat "$S/home/shop/shared/.env")"
o=$(st link media api --scope=read --no-env); KS=$(grep '^AWS_ACCESS_KEY_ID=' "$S/home/shop/shared/.env" | cut -d= -f2)
[[ "$o" == *"'api' reaches bucket 'media' (read)"*"For its environment:"*"AWS_BUCKET=media"* && "$(G '[.keys[] | .name] | sort')" == '["app-api","app-shop","cipi-system","uploads"]' ]] && ! grep -q "$KS" <<< "$o" && [[ ! -f "$S/home/api/shared/.env" ]] \
    && pass "a second app on the same bucket: another key, its own scope — the two share the storage, not the credentials" || fail "link 2: $o"
o=$(st link media blog); [[ "$o" == *"Its .env sets AWS_* already, outside what Cipi wrote for 'media': left as it is"*"AWS_BUCKET=media"* ]] && grep -qx 'AWS_BUCKET=on-aws' "$S/home/blog/shared/.env" && ! grep -q 'cipi storage' "$S/home/blog/shared/.env" \
    && pass "an app whose .env already names AWS_* of its own: the file is not touched, the values are shown" || fail "link conflict: $o"
o=$(st link media shop --scope=read); [[ "$(grep -c '^# >>> cipi storage: media >>>$' "$S/home/shop/shared/.env")" == 1 && "$(grep -c '^AWS_BUCKET=' "$S/home/shop/shared/.env")" == 1 ]] && jq -e '.links.shop.media == "read"' "$S/cfg/storage.json" >/dev/null && pass "link again: its lines once, its scope the new one" || fail "relink"
says "App 'ghost' not found" link media ghost && says "an app does not own a bucket it shares" link media shop --scope=full && jq -e '.links.shop.media == "read"' "$S/cfg/storage.json" >/dev/null && pass "an app that is not there, or full control for an app: refused" || fail "link refusals"
j=$(stj bucket show media --json); jq -e '.name == "media" and (.apps | sort == ["api", "blog", "shop"]) and (.keys | map(.name) | sort == ["app-api", "app-blog", "app-shop"]) and .quota.bytes == 5000000000 and .public == false and .lifecycle.expire_days == null and .cors == []' <<< "$j" >/dev/null \
    && pass "bucket show --json: what it holds, its quota, its apps, its keys and their scopes" || fail "show: $j"
o=$(st unlink media api); [[ "$o" == *"'api' no longer reaches bucket 'media' — the other apps on it are untouched"* && "$(G '[.keys[] | .name] | sort')" == '["app-blog","app-shop","cipi-system","uploads"]' ]] && grep -q "^AWS_ACCESS_KEY_ID=${KS}$" "$S/home/shop/shared/.env" \
    && pass "unlink: that app's key goes, the others' stay as they are" || fail "unlink: $o"
bash -c "$H storage_remove_app shop"; [[ "$(G '[.keys[] | .name] | sort')" == '["app-blog","cipi-system","uploads"]' ]] && jq -e '.links | has("shop") | not' "$S/cfg/storage.json" >/dev/null && [[ "$(G '.buckets | length')" == 1 ]] && grep -q 'storage_remove_app "\$app"' "${LIB}/app.sh" \
    && pass "an app that is deleted: its key goes with it; the bucket stays — others may share it" || fail "remove app"

echo "--- lifecycle, CORS"
o=$(st lifecycle media --expire-days=30 --prefix=tmp/ --abort-days=7)
[[ "$o" == *"objects under tmp/ are deleted 30 days after they were written; uploads left unfinished are cleaned after 7 days"*"Garage keeps no earlier version"* ]] \
    && jq -e '.Rules == [{ID: "cipi-expire", Status: "Enabled", Filter: {Prefix: "tmp/"}, Expiration: {Days: 30}}, {ID: "cipi-abort-uploads", Status: "Enabled", Filter: {Prefix: ""}, AbortIncompleteMultipartUpload: {DaysAfterInitiation: 7}}]' "$S/objects/.rules/media.lifecycle" >/dev/null \
    && grep -q "key=$(jq -r '.system_key.id' "$S/cfg/storage.json") --endpoint-url http://127.0.0.1:3900 s3api put-bucket-lifecycle-configuration --bucket media" "$S/aws.log" && pass "lifecycle: the two rules, written through the S3 API with Cipi's own key — and said that deleted is deleted" || fail "lifecycle: $o"
jq -e '.lifecycle == {expire_days: 30, expire_prefix: "tmp/", abort_days: 7}' <<< "$(stj bucket show media --json)" >/dev/null && o=$(st lifecycle media off) && [[ "$o" == *"deletes nothing by itself any more"* && ! -f "$S/objects/.rules/media.lifecycle" ]] && pass "…read back in bucket show; lifecycle off removes them" || fail "lifecycle read/off"
says "--expire-days=30" lifecycle media && says "--expire-days is a number of days" lifecycle media --expire-days=0 && says "--prefix is the start" lifecycle media --expire-days=3 '--prefix=../x y' && says "--abort-days is a number of days" lifecycle media --abort-days=soon && [[ ! -f "$S/objects/.rules/media.lifecycle" ]] && pass "no rule, zero days, a prefix that is none: refused" || fail "lifecycle refusals"
o=$(st cors media https://app.example.com 'https://*.example.org'); [[ "$o" == *"answers the scripts of https://*.example.org, https://app.example.com"* ]] && jq -e '.CORSRules[0].AllowedOrigins == ["https://*.example.org", "https://app.example.com"] and (.CORSRules[0].AllowedMethods | index("PUT"))' "$S/objects/.rules/media.cors" >/dev/null \
    && jq -e '.cors == ["https://*.example.org", "https://app.example.com"]' <<< "$(stj bucket show media --json)" >/dev/null && says "is not an origin" cors media 'javascript:alert(1)' && says "answers no other site" cors media off && [[ ! -f "$S/objects/.rules/media.cors" ]] \
    && pass "cors: the origins whose pages may upload to it; what is not an origin is refused; off" || fail "cors: $o"

echo "--- from outside"
says "On which domain?" public media on && says "'shop.test' is an app's domain" public media on --domain=shop.test && says "is an app's domain" public media on --domain=www.blog.test && says "On which domain?" public media on '--domain=bad domain;' && [[ "$(G '[.buckets[] | .web // false]')" == '[false]' ]] \
    && pass "public without a domain, or on an app's own domain or alias: refused, the bucket stays private" || fail "public refusals"
o=$(st public media on --domain=media.example.test); V="$S/sites/cipi-storage-pub-media"
[[ "$o" == *"Anyone can read 'media' at http://media.example.test/<object> — reading only: writing still takes a key"*"No certificate yet"* && "$(G '[.buckets[] | .web]')" == '[true]' && -L "$S/enabled/cipi-storage-pub-media" ]] && grep -q 'server_name media.example.test;' "$V" && grep -q 'proxy_pass http://127.0.0.1:3902;' "$V" \
    && grep -q 'proxy_set_header Host media.web.cipi.internal;' "$V" && ! grep -q '3900\|3903' "$V" && grep -q '^storage_config|Cipi Storage: bucket media is public' "$S/notify.log" && pass "public on: a site in front of Garage's web listener, for that bucket alone — never its S3 or admin port; notified" || fail "public: $o / $(cat "$V" 2>&1)"
o=$(bash -c "$H STORAGE_FAKE_CERT=1; storage_command public media on --domain=media.example.test" 2>&1); grep -q 'listen 443 ssl;' "$V" && grep -q 'ssl_certificate /etc/letsencrypt/live/media.example.test/fullchain.pem;' "$V" && grep -q 'return 301 https://' "$V" && [[ "$o" == *"https://media.example.test/"* ]] && pass "with a certificate: HTTPS, and HTTP sent to it" || fail "public https: $o"
if command -v nginx >/dev/null 2>&1; then
    printf '%s\n' "pid $S/nginx.pid;" "error_log $S/nginx-err.log;" "events {}" "http { access_log off; include $S/sites/cipi-storage-pub-media; }" > "$S/nginx.conf"; st public media on --domain=media.example.test >/dev/null
    nginx -t -c "$S/nginx.conf" >/dev/null 2>&1 && pass "nginx -t takes the site as written" || fail "nginx -t: $(nginx -t -c "$S/nginx.conf" 2>&1 | head -3)"
else echo "  (nginx not installed: the site is not read by nginx -t)"; fi
jq -e '.public == true and .domain == "media.example.test"' <<< "$(stj bucket show media --json)" >/dev/null && o=$(st public media off) && [[ "$o" == *"private again"* && ! -e "$V" && ! -e "$S/enabled/cipi-storage-pub-media" && "$(G '[.buckets[] | .web]')" == '[false]' ]] && pass "public off: the site gone, the bucket private" || fail "public off: $o"
o=$(st endpoint s3.example.test); E="$S/sites/cipi-storage-s3"
[[ "$o" == *"The S3 API answers at http://s3.example.test — endpoint for other servers, path-style, region garage. A key is asked, as always."* ]] && grep -q 'proxy_pass http://127.0.0.1:3900;' "$E" && grep -q 'proxy_set_header Host \$host;' "$E" && grep -q 'client_max_body_size 0;' "$E" && ! grep -q '3903' "$E" \
    && jq -e '.endpoint == "s3.example.test"' <<< "$(stj --json)" >/dev/null && o=$(st endpoint off) && [[ ! -e "$E" ]] && jq -e '.endpoint == null' <<< "$(stj --json)" >/dev/null && pass "endpoint <domain>: the S3 API on a domain, for other servers — the admin API never; endpoint off" || fail "endpoint: $o"

echo "--- a bucket as one file, and in a backup profile"
mkdir -p "$S/objects/media/avatars"; echo "one" > "$S/objects/media/a.txt"; head -c 5000 /dev/urandom > "$S/objects/media/avatars/u1.png"
jq -e '.objects == 2 and .bytes > 5000' <<< "$(stj bucket show media --json)" >/dev/null && pass "what it holds, counted by Garage" || fail "usage"
o=$(st export media "$S/out/media.tar.gz"); [[ "$o" == *"'media' is in $S/out/media.tar.gz"* && "$(stat -c %a "$S/out/media.tar.gz")" == 600 && "$(tar -tzf "$S/out/media.tar.gz" | sort | tr '\n' ' ')" == "bucket.json objects/ objects/a.txt objects/avatars/ objects/avatars/u1.png " ]] \
    && [[ "$(tar -xzOf "$S/out/media.tar.gz" bucket.json | jq -c '[.name, .quota.bytes]')" == '["media",5000000000]' ]] && pass "export: its objects and, beside them, its settings — one file, root's alone" || fail "export: $o / $(tar -tzf "$S/out/media.tar.gz" 2>&1 | tr '\n' ' ')"
st bucket create restored >/dev/null; o=$(st import restored "$S/out/media.tar.gz"); [[ "$o" == *"2 object(s) written to 'restored'"* ]] && cmp -s "$S/objects/media/avatars/u1.png" "$S/objects/restored/avatars/u1.png" && pass "import: the objects back, byte for byte, into a bucket" || fail "import: $o"
( cd "$TMP" && mkdir -p evil/objects && echo x > evil/objects/ok && tar -czf "$S/out/evil.tar.gz" -C evil objects --transform 's,objects/ok,objects/../../escaped,' 2>/dev/null ); printf 'x' > "$TMP/other"; tar -czf "$S/out/other.tar.gz" -C "$TMP" other
o=$(st import restored "$S/out/evil.tar.gz"); o2=$(st import restored "$S/out/other.tar.gz"); [[ "$o" == *"holds names that leave its folder"* || "$o" == *"is not an export of a bucket"* ]] && [[ "$o2" == *"is not an export of a bucket"* ]] && [[ ! -e "$TMP/escaped" && ! -e "$S/escaped" ]] \
    && pass "an archive that is not an export, or whose names leave its folder: not imported" || fail "import guard: $o / $o2"
o=$(SUDO_USER=www-data bash -c "$H storage_command export media '$S/out/x.tar.gz'" 2>&1) || true; [[ "$o" == *"at the server's shell"* && ! -f "$S/out/x.tar.gz" ]] && pass "export and import name a file of the server: not from the panel" || fail "panel export: $o"
o=$(st bucket delete media --yes); [[ "$o" == *"'media' is not empty"* && "$(G '[.buckets[] | .alias] | sort')" == '["media","restored"]' ]] && pass "a bucket with objects in it is not deleted" || fail "delete full: $o"
# The backup profile's part, with backup.sh's own selection and the export it calls.
printf '%s\n' "source '$S/h.sh'; set +e" "source '${LIB}/backup.sh' 2>/dev/null" "_bk_cfg() { cat '$S/cfg/backup.json'; }" > "$S/bk.sh"
echo '{"profiles":{"media":{"scope":"storage","buckets":["med*","nope"]},"all":{"scope":"all","buckets":[]},"every":{"scope":"all","buckets":["*"]}}}' > "$S/cfg/backup.json"
[[ "$(bash -c "source '$S/bk.sh'; _bk_select_buckets media" 2>/dev/null | tr '\n' ' ')" == "media " && -z "$(bash -c "source '$S/bk.sh'; _bk_select_buckets all" 2>/dev/null)" && "$(bash -c "source '$S/bk.sh'; _bk_select_buckets every" 2>/dev/null | tr '\n' ' ')" == "media restored " ]] \
    && pass "a backup profile keeps the buckets it names (--buckets=, with * for several) — none until named" || fail "select: $(bash -c "source '$S/bk.sh'; _bk_select_buckets media" 2>&1)"
grep -q 'cipi storage import <bucket> ${dest}/storage/<bucket>.tar.gz' "${LIB}/backup.sh" && pass "a fetched backup says how to put a bucket back (cipi storage import)" || fail "fetch: no word on the buckets"
grep -q 'all|files|db|storage) json=' "${LIB}/backup.sh" && grep -q -- '--scope=storage needs the buckets to keep' "${LIB}/backup.sh" && grep -q 'storage_export_bucket "$bkt" "${tmp}/storage/${bkt}.tar.gz"' "${LIB}/backup.sh" && grep -q 'buckets:$bkts' "${LIB}/backup.sh" \
    && grep -q "buckets: (\$prof.buckets // \[\])" "${LIB}/backup.sh" && pass "backup: a scope of its own (storage), each bucket an archive beside the apps' and the databases', named in the manifest and in the profile's JSON" || fail "backup wiring"
o=$(bash -c "$H AWS_STUB_SYNC_FAILS=1 storage_export_bucket media '$S/out/fail.tar.gz'" 2>&1); rc=$?; [[ $rc -ne 0 && "$o" == *"QuotaExceeded"* && ! -f "$S/out/fail.tar.gz" ]] && [[ -z "$(ls -A "$S/out" | grep '^\.cipi-storage' || true)" ]] && pass "an export that fails leaves no half archive and no folder behind — the backup records the bucket as failed" || fail "export fail: rc=$rc $o"

echo "--- removed"
rm -rf "$S/objects/restored"/*; says "--yes to go ahead" bucket delete restored && [[ "$(G '.buckets | length')" == 2 ]] && o=$(st bucket delete restored --yes) && [[ "$o" == *"Bucket 'restored' is deleted"* && "$(G '[.buckets[] | .alias]')" == '["media"]' ]] && pass "bucket delete waits for --yes, and takes an empty bucket" || fail "delete: $o"
says "opens nothing any more" key delete uploads --yes && says "No key 'cipi-system'" key delete cipi-system --yes && [[ "$(G '[.keys[] | .name] | index("cipi-system") != null')" == true ]] && pass "key delete; Cipi's own key is not one to delete" || fail "key delete"
says "--yes to go ahead" uninstall && [[ -d "$S/etc" ]] && o=$(st uninstall --yes) && [[ "$o" == *"Cipi Storage is removed — its data stays in $S/data"* && ! -d "$S/etc" && -d "$S/data/meta" ]] && jq -e '.installed == false' <<< "$(stj --json)" >/dev/null && pass "uninstall waits for --yes, and keeps the data unless --purge" || fail "uninstall: $o"

echo "--- the command, the panel, the help"
grep -q 'storage|s3) _maybe_cmd_help storage' "${ROOT}/cipi" && grep -q '_help_cmd "cipi storage link <bucket> <app>"' "${ROOT}/cipi" && grep -q '        storage)' "${LIB}/completion.sh" && grep -q '^storage_config|Services|' "${LIB}/notifications.sh" && pass "cipi storage is a command (s3); help, completion, a trigger" || fail "registration"
grep -q '/usr/local/bin/cipi storage link \*, ' "${LIB}/cipi-api-sudoers.sh" && ! grep -qE 'cipi storage \*,|cipi storage (export|import|uninstall)' "${LIB}/cipi-api-sudoers.sh" && ! grep -E '\* [^,\\]' "${LIB}/cipi-api-sudoers.sh" | grep -q storage \
    && pass "the panel runs it — not export, import or uninstall" || fail "sudoers"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
