#!/bin/bash
# Cipi — AWS: SES and S3, end to end against a stand-in AWS CLI
# (tests/fixtures/fake-aws.py), with real app users.
#  - Laravel: mail on, storage on (public prefix), mail off, storage off:
#    .env says what is attached at every step and is back byte for byte at
#    the end; the IAM user is created with the boundary, carries a policy
#    naming only its identity and bucket, and is deleted when nothing is left.
#  - An app that already uses AWS keys of its own is refused without --force,
#    before anything is created.
#  - Symfony: MAILER_DSN set, and its earlier value back after off.
#  - WordPress (Cipi's wp-config.php): Cipi's lines written as the app's user,
#    php -l clean, and gone after off.
#  - destroy: needs --confirm=<app>; refuses a bucket that is not empty.
# Needs root, useradd, sudo, jq, perl, python3, openssl — a throwaway
# container: it creates three users (awslar, awssym, awswp) and removes them.
# Run from repo root: bash tests/verify-aws-flow.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(id -u)" -ne 0 ]] || ! command -v useradd >/dev/null 2>&1 || ! command -v sudo >/dev/null 2>&1; then
    echo "  (skipped: needs root, useradd and sudo — run it in a throwaway container)"; exit 0
fi
for c in jq perl python3 openssl; do command -v "$c" >/dev/null 2>&1 || { echo "  ($c not installed)"; exit 1; }; done
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
USERS=(awslar awssym awswp)
cleanup() {
    local u
    for u in "${USERS[@]}"; do id "$u" &>/dev/null && userdel -r "$u" &>/dev/null; done
    rm -rf "${TMP:?}"
}
trap cleanup EXIT
for u in "${USERS[@]}"; do
    id "$u" &>/dev/null && { echo "  (user $u exists already: not touching it)"; exit 1; }
    useradd -m -d "/home/${u}" -s /bin/bash "$u" || exit 1
    mkdir -p "/home/${u}/shared"; chown -R "${u}:${u}" "/home/${u}"
done

export FAKE_AWS_STATE="${TMP}/aws"; mkdir -p "$FAKE_AWS_STATE" "${TMP}/bin"
cp "${ROOT}/tests/fixtures/fake-aws.py" "${TMP}/bin/aws"; chmod 755 "${TMP}/bin/aws"
export PATH="${TMP}/bin:${PATH}"

CIPI_LIB="${ROOT}/lib"; CIPI_CONFIG="${TMP}/etc"; CIPI_LOG="${TMP}/log"
mkdir -p "$CIPI_CONFIG" "$CIPI_LOG"; chmod 700 "$CIPI_CONFIG"
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh" || { echo "common.sh does not load"; exit 1; }
openssl rand -hex 32 > "${CIPI_CONFIG}/.vault_key"; chmod 600 "${CIPI_CONFIG}/.vault_key"
# shellcheck source=/dev/null
source "${CIPI_LIB}/aws.sh"
_aws_libs
hostname() { echo testhost; }

jq -n '{
  awslar: {domain: "lar.example.com", aliases: ["www.lar.example.com"], php: "8.4", user: "awslar"},
  awssym: {domain: "sym.example.com", php: "8.4", custom: "true", framework: "symfony", user: "awssym"},
  awswp:  {domain: "wp.example.com",  php: "8.4", custom: "true", framework: "wordpress", docroot: "", user: "awswp"}
}' | vault_write apps.json
jq -n '{account: "123456789012", region: "eu-south-1", instance: "i-0abc", role: "cipi-server"}' | vault_write aws.json

fake() { jq "$1" "${FAKE_AWS_STATE}/state.json"; }
envf() { cat "/home/$1/shared/.env"; }
# Each step in a subshell: the commands exit on refusal, as they do in cipi.
run() { ( "$@" ) > "${TMP}/out" 2>&1; }

echo "=== AWS flow ==="
echo "--- Laravel"
L=/home/awslar/shared/.env
cat > "$L" <<'EOF'
APP_NAME=Lar
MAIL_MAILER=smtp
MAIL_HOST=127.0.0.1
FILESYSTEM_DISK=local
AWS_ACCESS_KEY_ID=
AWS_SECRET_ACCESS_KEY=
AWS_DEFAULT_REGION=us-east-1
AWS_BUCKET=
EOF
chown awslar:awslar "$L"; chmod 640 "$L"; cp "$L" "${TMP}/lar.orig"

run _aws_mail_on awslar --domain=example.com && pass "mail on (parent domain of the app)" || fail "mail on: $(cat "${TMP}/out")"
grep -qx 'MAIL_MAILER=ses' "$L" && grep -qx 'AWS_DEFAULT_REGION=eu-south-1' "$L" && grep -qE '^AWS_ACCESS_KEY_ID=AKIA[A-Z0-9]{16}$' "$L" \
    && pass ".env: SES mailer, region, the app's key" || fail ".env after mail on: $(envf awslar)"
grep -qx 'FILESYSTEM_DISK=local' "$L" && pass ".env: the disk is left alone" || fail "disk changed by mail"
[[ "$(stat -c %U "$L")" == awslar ]] && pass ".env still the app's file" || fail ".env owner $(stat -c %U "$L")"
[[ "$(fake '.users["cipi-awslar"].boundary')" == '"arn:aws:iam::123456789012:policy/cipi-app-boundary"' ]] \
    && [[ "$(fake '.users["cipi-awslar"].path')" == '"/cipi/"' ]] && pass "IAM user under /cipi/ with the boundary" || fail "user: $(fake '.users')"
fake '.users["cipi-awslar"].policies["cipi-app"].Statement[] | select(.Sid == "SendMail") | .Resource' | grep -q 'identity/example.com' \
    && pass "its policy names its identity" || fail "policy: $(fake '.users["cipi-awslar"].policies')"
[[ "$(fake '.identities["example.com"].tags | join(",")')" == '"Key=cipi:server,Value=testhost,Key=cipi:app,Value=awslar"' ]] \
    && pass "SES identity created, tagged" || fail "identity: $(fake '.identities')"
grep -q 'tok1abc._domainkey.example.com' "${TMP}/out" && pass "DKIM records printed" || fail "no DKIM records"
grep -q 'sandbox' "${TMP}/out" && pass "SES sandbox pointed out" || fail "no sandbox note"
vault_read apps.json | jq -e '.awslar.aws.key_secret | length == 40' >/dev/null && pass "secret kept in the vault" || fail "secret not in vault"
_update_apps_public
jq -e '.awslar.aws | (.user == "cipi-awslar") and (.mail.domain == "example.com") and (has("key_secret") | not) and (has("env_prev") | not)' \
    "${CIPI_CONFIG}/apps-public.json" >/dev/null 2>&1 && pass "apps-public.json: user and domain, no secret" || fail "apps-public.json: $(jq -c '.awslar.aws' "${CIPI_CONFIG}/apps-public.json" 2>&1)"
run _aws_status awslar --json && jq -e '.mail.domain == "example.com" and (.key_id | startswith("AKIA")) and (has("key_secret") | not)' "${TMP}/out" >/dev/null \
    && pass "status --json: no secret" || fail "status json: $(cat "${TMP}/out")"
OLDK=$(vault_read apps.json | jq -r '.awslar.aws.key_id')
run _aws_keys_cmd awslar rotate && NEWK=$(vault_read apps.json | jq -r '.awslar.aws.key_id') && [[ "$NEWK" != "$OLDK" ]] \
    && grep -qx "AWS_ACCESS_KEY_ID=${NEWK}" "$L" && [[ "$(fake '.users["cipi-awslar"].keys | join(",")')" == "\"${NEWK}\"" ]] \
    && pass "keys rotate: new key in .env, old one deleted" || fail "rotate: $(cat "${TMP}/out")"

run _aws_status awslar --json && jq -e '.target == "laravel" and .mail.domain == "example.com" and .mail.attached and (.mail.verified | not)
    and .mail.sandbox and .mail.max_24h == 200 and (.mail.records | length == 3) and .mail.records[0].name == "tok1abc._domainkey.example.com"
    and .storage == null and (tostring | test("key_secret|env_prev") | not)' "${TMP}/out" >/dev/null \
    && pass "status <app> --json: DKIM records, sandbox, no secret" || fail "status app json: $(cat "${TMP}/out")"
run _aws_doctor awslar --json && jq -e '.app == "awslar" and (.ok | not) and ([.checks[] | select(.status == "fail") | .item] | index("aws/aws-sdk-php") != null)' "${TMP}/out" >/dev/null \
    && pass "doctor --json: the missing package" || fail "doctor json: $(cat "${TMP}/out")"
run _aws_status --json && jq -e '.installed and .account == "123456789012" and .boundary_policy == "cipi-app-boundary" and .apps[0].app == "awslar" and .apps[0].mail == "example.com"' "${TMP}/out" >/dev/null \
    && pass "status --json: the server and its apps" || fail "server json: $(cat "${TMP}/out")"
( _aws_identity_doc() { echo '{"accountId":"123456789012","region":"eu-south-1"}'; }; _aws_policy_cmd --json ) > "${TMP}/out" 2>&1 \
    && jq -e '.account == "123456789012" and .boundary_name == "cipi-app-boundary" and (.server_policy.Statement | length > 5)
        and ([.boundary_policy.Statement[] | select(.Sid | startswith("Lambda") | not)] | length == 5)
        and ([.boundary_policy.Statement[].Sid] | index("AppQueues") != null)
        and .server_lambda_policy_name == "cipi-server-lambda" and (.server_lambda_policy.Statement | length > 10)
        and .server_data_policy_name == "cipi-server-data" and (.server_data_policy.Statement | length > 5)' "${TMP}/out" >/dev/null \
    && pass "policy --json (with the Lambda and the data policies)" || fail "policy json: $(cat "${TMP}/out")"

run _aws_storage_on awslar --public=avatars/ && pass "storage on" || fail "storage on: $(cat "${TMP}/out")"
BK=$(vault_read apps.json | jq -r '.awslar.aws.storage.bucket')
_aws_bucket_ok "$BK" && pass "bucket ${BK}" || fail "bucket name '${BK}'"
grep -qx 'FILESYSTEM_DISK=s3' "$L" && grep -qx "AWS_BUCKET=${BK}" "$L" && pass ".env: s3 disk and bucket" || fail ".env after storage: $(envf awslar)"
fake ".buckets[\"${BK}\"].config[\"put-bucket-policy\"]" | grep -q 'avatars/\*' && pass "bucket policy: avatars/ public" || fail "bucket policy: $(fake ".buckets[\"${BK}\"].config")"
fake ".buckets[\"${BK}\"].config[\"put-public-access-block\"][3]" | grep -q 'BlockPublicPolicy=false' && pass "public access opened for the policy only" || fail "public access block"
[[ "$(fake '.users["cipi-awslar"].keys | length')" == 1 ]] && pass "still one access key" || fail "keys: $(fake '.users["cipi-awslar"].keys')"
fake '[.users["cipi-awslar"].policies["cipi-app"].Statement[].Sid] | join(",")' | grep -q 'SendMail,ReadMailSettings,Bucket,Objects' \
    && pass "policy: identity and bucket" || fail "policy after storage"

run _aws_storage_on awslar --public=none && pass "storage: public prefixes removed" || fail "public none: $(cat "${TMP}/out")"
fake ".buckets[\"${BK}\"].config[\"put-bucket-policy\"]" | grep -q 'PublicRead' && fail "PublicRead still there" || pass "bucket private again"

run _aws_mail_off awslar && pass "mail off" || fail "mail off: $(cat "${TMP}/out")"
grep -qx 'MAIL_MAILER=smtp' "$L" && grep -qE '^AWS_ACCESS_KEY_ID=AKIA' "$L" && pass ".env: SMTP back, keys kept for S3" || fail ".env after mail off: $(envf awslar)"
fake '[.users["cipi-awslar"].policies["cipi-app"].Statement[].Sid] | join(",")' | grep -q '^"Bucket,Objects"$' \
    && pass "policy: the identity is out" || fail "policy after mail off"
[[ "$(fake '.identities | has("example.com")')" == true ]] && pass "the identity stays in SES" || fail "identity deleted by off"

run _aws_storage_off awslar && pass "storage off" || fail "storage off: $(cat "${TMP}/out")"
cmp -s "$L" "${TMP}/lar.orig" && pass ".env back byte for byte" || fail ".env not restored: $(diff "${TMP}/lar.orig" "$L")"
[[ "$(fake '.users | has("cipi-awslar")')" == false ]] && pass "IAM user deleted, nothing attached" || fail "user left: $(fake '.users')"
[[ "$(fake ".buckets | has(\"${BK}\")")" == true ]] && pass "the bucket stays" || fail "bucket deleted by off"

run _aws_storage_destroy awslar && fail "destroy without --confirm" || pass "destroy needs --confirm"
( export SUDO_USER=www-data; _aws_storage_destroy awslar --confirm=awslar ) > "${TMP}/out" 2>&1 && fail "destroy from the panel" \
    || { grep -q "server's shell" "${TMP}/out" && pass "destroy refused from the panel (www-data)" || fail "panel refusal: $(cat "${TMP}/out")"; }
( export SUDO_USER=www-data; _aws_uninstall ) > "${TMP}/out" 2>&1 && fail "uninstall from the panel" || pass "uninstall refused from the panel"

python3 - "${FAKE_AWS_STATE}/state.json" "$BK" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1])); s["buckets"][sys.argv[2]]["objects"] = 3; json.dump(s, open(sys.argv[1], "w"))
EOF
run _aws_storage_destroy awslar --confirm=awslar && fail "a bucket with files deleted" || pass "a bucket with files is not deleted"
python3 - "${FAKE_AWS_STATE}/state.json" "$BK" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1])); s["buckets"][sys.argv[2]]["objects"] = 0; json.dump(s, open(sys.argv[1], "w"))
EOF
run _aws_storage_destroy awslar --confirm=awslar && [[ "$(fake ".buckets | has(\"${BK}\")")" == false ]] && pass "an empty bucket is deleted" || fail "destroy: $(cat "${TMP}/out")"
run _aws_mail_destroy awslar --confirm=awslar && [[ "$(fake '.identities | has("example.com")')" == false ]] && pass "identity destroyed" || fail "mail destroy: $(cat "${TMP}/out")"
[[ "$(vault_read apps.json | jq -c '.awslar.aws // null')" == null ]] && pass "nothing left in apps.json" || fail "state left: $(vault_read apps.json | jq -c .awslar.aws)"

echo "--- keys of the app's own"
sed -i 's/^AWS_ACCESS_KEY_ID=$/AWS_ACCESS_KEY_ID=AKIAOWNKEY0000000000/' "$L"
N=$(wc -l < "${FAKE_AWS_STATE}/calls.log")
run _aws_storage_on awslar && fail "own keys replaced without --force" || pass "own AWS keys: refused without --force"
[[ "$(wc -l < "${FAKE_AWS_STATE}/calls.log")" == "$N" ]] && pass "…before any call to AWS" || fail "AWS called before the refusal"
run _aws_storage_on awslar --force && pass "--force" || fail "force: $(cat "${TMP}/out")"
run _aws_storage_off awslar && grep -qx 'AWS_ACCESS_KEY_ID=AKIAOWNKEY0000000000' "$L" && pass "own key back after off" || fail "own key: $(envf awslar)"

echo "--- Symfony"
S=/home/awssym/shared/.env
printf '%s\n' 'APP_ENV=prod' 'MAILER_DSN=smtp://user:pass@mail.example.com:587' > "$S"; chown awssym:awssym "$S"; cp "$S" "${TMP}/sym.orig"
run _aws_mail_on awssym --domain=sym.example.com && pass "mail on" || fail "symfony mail on: $(cat "${TMP}/out")"
grep -qE '^MAILER_DSN="?ses\+api://AKIA[A-Z0-9]{16}:[^@]+@default\?region=eu-south-1"?$' "$S" && pass "MAILER_DSN: SES API with the app's key" || fail "MAILER_DSN: $(envf awssym)"
run _aws_mail_off awssym && cmp -s "$S" "${TMP}/sym.orig" && pass "off: the SMTP DSN back, .env as it was" || fail "symfony off: $(diff "${TMP}/sym.orig" "$S")"

echo "--- WordPress"
W=/home/awswp/shared/wp-config.php
cat > "$W" <<'PHP'
<?php
$table_prefix = 'wp_';

/* Add any custom values between this line and the "stop editing" line. */



/* That's all, stop editing! Happy publishing. */

if ( ! defined( 'ABSPATH' ) ) {
	define( 'ABSPATH', __DIR__ . '/' );
}

if ( defined( 'CIPI_NEVER' ) ) { require_once ABSPATH . 'wp-settings.php'; }
PHP
chown awswp:awswp "$W"; chmod 640 "$W"; cp "$W" "${TMP}/wp.orig"
run _aws_mail_on awswp --domain=wp.example.com && pass "mail on" || fail "wp mail on: $(cat "${TMP}/out")"
run _aws_storage_on awswp --public=wp-content/uploads/ && pass "storage on" || fail "wp storage on: $(cat "${TMP}/out")"
grep -q "define( 'WPOSES_AWS_ACCESS_KEY_ID', 'AKIA" "$W" && grep -q "'bucket' => 'cipi-awswp-" "$W" && pass "Cipi's lines in wp-config.php" || fail "wp-config: $(cat "$W")"
[[ "$(stat -c %U "$W")" == awswp ]] && pass "wp-config.php still the app's file" || fail "owner $(stat -c %U "$W")"
if command -v php >/dev/null 2>&1; then php -n -l "$W" >/dev/null 2>&1 && pass "php -l clean" || fail "php -l"; fi
[[ ! -e /home/awswp/shared/.env ]] && pass "no .env written for classic WordPress" || fail ".env written"
run _aws_storage_sync awswp && fail "sync without the uploads folder" || pass "sync: a missing folder is refused"
mkdir -p /home/awswp/shared/wp-content/uploads; chown -R awswp:awswp /home/awswp/shared/wp-content
run _aws_storage_sync awswp && grep -q '"s3", "sync", "/home/awswp/shared/wp-content/uploads", "s3://cipi-awswp-' "${FAKE_AWS_STATE}/calls.log" \
    && pass "sync: uploads to wp-content/uploads/" || fail "sync: $(cat "${TMP}/out")"
run _aws_storage_sync awswp --from=../../etc && fail "sync outside ~/shared" || pass "sync: no path outside ~/shared"
run _aws_mail_off awswp && run _aws_storage_off awswp && cmp -s "$W" "${TMP}/wp.orig" && pass "off: wp-config.php as it was" || fail "wp off: $(diff "${TMP}/wp.orig" "$W")"

echo "--- cipi.yml plan"
_YML_ACTIONS=(); _YML_BLOCKERS=()
_aws_yml_plan awslar '{"mail":{"domain":"lar.example.com"},"storage":{"public":["avatars/"]}}'
[[ "${#_YML_ACTIONS[@]}" == 2 && "${_YML_ACTIONS[0]}" == "aws-mail|on:lar.example.com|"* && "${_YML_ACTIONS[1]}" == "aws-storage|on:avatars/|"* ]] \
    && pass "plan: mail on, storage on" || fail "plan: ${_YML_ACTIONS[*]} / ${_YML_BLOCKERS[*]}"
_YML_ACTIONS=(); _YML_BLOCKERS=()
_aws_yml_plan awslar '{"mail":{"domain":"other.org"}}'
[[ "${#_YML_BLOCKERS[@]}" == 1 && "${_YML_BLOCKERS[0]}" == *"not a domain of"* ]] && pass "plan: a domain of another site is blocked" || fail "plan blocker: ${_YML_BLOCKERS[*]}"

echo ""
echo "Passed: ${PASS}  Failed: ${FAIL}"
[[ $FAIL -eq 0 ]]
