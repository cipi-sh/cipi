#!/bin/bash
# Cipi — AWS: SES and S3 for an app (lib/aws.sh, aws: in cipi.yml).
#  - The IAM policies: the server role may create app users only with the
#    cipi-app-boundary and never remove or change it; every S3 resource is a
#    cipi-* bucket; an app's own policy names only its identity and bucket.
#  - What each framework is given: Laravel (MAIL_MAILER, FILESYSTEM_DISK,
#    AWS_*), Symfony (MAILER_DSN with the secret percent-encoded, AWS_*),
#    WordPress (Cipi's lines in wp-config.php, read by WP Offload SES and
#    WP Offload Media) — checked with php -l and by running the file.
#  - The metadata guard: one UFW rule before the COMMIT of *filter, written
#    once, removed byte for byte.
#  - cipi.yml: aws.mail.domain and aws.storage[.public] accepted and
#    normalised (database, cache and queues: tests/verify-aws-data.sh).
# Needs jq, perl, python3; php for the wp-config.php checks (skipped without).
# Run from repo root: bash tests/verify-aws.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
for c in jq perl python3; do command -v "$c" >/dev/null 2>&1 || { echo "  ($c not installed)"; exit 1; }; done

echo "=== AWS: SES and S3 ==="
for f in "${ROOT}/cipi" "${LIB}/aws.sh" "${LIB}/yml.sh" "${LIB}/completion.sh" "${LIB}/backup.sh" "${LIB}/common.sh"; do
    bash -n "$f" && pass "$(basename "$f") parses" || fail "$(basename "$f") parse"
done

# lib/aws.sh with what it needs of common.sh, in a sandbox.
CIPI_CONFIG="${TMP}/etc"; CIPI_LIB="$LIB"; mkdir -p "$CIPI_CONFIG"
GREEN=""; RED=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
error() { echo "ERROR: $*" >&2; }; warn() { :; }; info() { :; }; step() { :; }; success() { :; }
vault_read() { [[ -f "${CIPI_CONFIG}/$1" ]] && cat "${CIPI_CONFIG}/$1" || echo '{}'; }
# shellcheck source=/dev/null
source "${LIB}/aws.sh" || { fail "aws.sh does not load"; exit 1; }
pass "aws.sh loads"

echo "--- IAM policies"
ACCT=123456789012
B=$(_aws_policy_boundary)
jq -e . <<< "$B" >/dev/null && pass "boundary: valid JSON" || fail "boundary JSON"
# SES and S3 for the apps; the Lambda statements (logs, network interfaces,
# /cipi/ parameters, invoking cipi-*) are what the functions and the proxy of
# cipi serverless need — tests/verify-serverless.sh checks them.
# AppQueues (the apps' own SQS queues, *-cipi-*) is cipi aws queues' —
# tests/verify-aws-data.sh checks it.
jq -e '[.Statement[] | select((.Sid | startswith("Lambda")) or .Sid == "AppQueues" | not) | .Action[]] | all(startswith("ses:") or startswith("s3:"))' <<< "$B" >/dev/null \
    && jq -e '[.Statement[].Action[]] | all(startswith("iam:") | not)' <<< "$B" >/dev/null \
    && pass "boundary: SES and S3 for the apps, Lambda's and SQS's own statements, no IAM" || fail "boundary grants more than SES and S3"
jq -e '[.Statement[] | select(.Action[] | startswith("s3:")) | .Resource] | all(startswith("arn:aws:s3:::cipi-"))' <<< "$B" >/dev/null \
    && pass "boundary: S3 only on cipi-* buckets" || fail "boundary S3 resources"

S=$(_aws_policy_server "$ACCT")
jq -e . <<< "$S" >/dev/null && pass "server role: valid JSON" || fail "server role JSON"
jq -e --arg b "arn:aws:iam::${ACCT}:policy/cipi-app-boundary" \
    '.Statement[] | select(.Action == ["iam:CreateUser"]) | .Condition.StringEquals["iam:PermissionsBoundary"] == $b' <<< "$S" >/dev/null \
    && pass "server role: users created only with the boundary" || fail "CreateUser without the boundary condition"
jq -e '[.Statement[] | select(.Effect == "Deny") | .Action[]] | index("iam:DeleteUserPermissionsBoundary") != null and index("iam:CreatePolicyVersion") != null' <<< "$S" >/dev/null \
    && pass "server role: the boundary can be neither removed nor changed" || fail "boundary not protected"
jq -e --arg u "arn:aws:iam::${ACCT}:user/cipi/*" \
    '[.Statement[] | select(.Effect == "Allow") | select(.Action[] | startswith("iam:")) | .Resource]
     | all(. == $u or (type == "string" and endswith(":policy/cipi-app-boundary")))' <<< "$S" >/dev/null \
    && pass "server role: IAM only on /cipi/ users (and reading the boundary)" || fail "IAM resources too wide"
jq -e '[.Statement[] | select(.Effect == "Allow") | select(.Action[] | startswith("s3:")) | .Resource] | all(startswith("arn:aws:s3:::cipi-"))' <<< "$S" >/dev/null \
    && pass "server role: S3 only on cipi-* buckets" || fail "server role S3 resources"
jq -e '[.Statement[].Action[]] | all(test("\\*") | not)' <<< "$S" >/dev/null \
    && pass "server role: no wildcard action" || fail "wildcard action in the server role"

A=$(_aws_policy_app "$ACCT" eu-south-1 myapp.com cipi-myapp-1a2b3c4d)
jq -e '.Statement[] | select(.Sid == "SendMail") | .Resource == "arn:aws:ses:eu-south-1:123456789012:identity/myapp.com"' <<< "$A" >/dev/null \
    && pass "app policy: sends as its own identity only" || fail "app SES resource"
jq -e '[.Statement[] | select(.Sid == "Bucket" or .Sid == "Objects") | .Resource] == ["arn:aws:s3:::cipi-myapp-1a2b3c4d", "arn:aws:s3:::cipi-myapp-1a2b3c4d/*"]' <<< "$A" >/dev/null \
    && pass "app policy: its own bucket only" || fail "app S3 resources"
jq -e '[.Statement[].Sid] == ["Bucket", "Objects"]' <<< "$(_aws_policy_app "$ACCT" eu-south-1 "" cipi-myapp-1a2b3c4d)" >/dev/null \
    && pass "app policy: no mail, no SES statement" || fail "app policy without mail"
jq -e '.Statement == []' <<< "$(_aws_policy_app "$ACCT" eu-south-1 "" "")" >/dev/null \
    && pass "app policy: nothing attached, nothing allowed" || fail "empty app policy"

echo "--- checks"
_aws_domain_ok myapp.com && _aws_domain_ok mail.my-app.co.uk && ! _aws_domain_ok 'My App.com' && ! _aws_domain_ok '-x.com' \
    && pass "domains" || fail "domain check"
_aws_prefix_ok avatars/ && _aws_prefix_ok media/public/ && ! _aws_prefix_ok avatars && ! _aws_prefix_ok ../x/ \
    && ! _aws_prefix_ok /abs/ && ! _aws_prefix_ok 'a//b/' && ! _aws_prefix_ok 'A*/' \
    && pass "public prefixes" || fail "prefix check"
_aws_bucket_ok cipi-myapp-1a2b3c4d && ! _aws_bucket_ok other-bucket && ! _aws_bucket_ok 'cipi-My' \
    && pass "bucket names" || fail "bucket check"
[[ "$(_aws_urlencode 'ab/c+d=e')" == 'ab%2Fc%2Bd%3De' ]] && pass "percent-encoding of the secret" || fail "urlencode: $(_aws_urlencode 'ab/c+d=e')"

echo "--- what each framework is given"
KID=AKIAABCDEFGHIJKLMNOP; SEC='wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY'; BK=cipi-myapp-1a2b3c4d
L=$(_aws_env_desired laravel "$KID" "$SEC" eu-south-1 myapp.com "$BK")
grep -qx 'MAIL_MAILER=ses' <<< "$L" && grep -qx 'FILESYSTEM_DISK=s3' <<< "$L" && grep -qx "AWS_BUCKET=${BK}" <<< "$L" \
    && grep -qx "AWS_ACCESS_KEY_ID=${KID}" <<< "$L" && grep -qx 'AWS_DEFAULT_REGION=eu-south-1' <<< "$L" \
    && pass "Laravel: mailer, disk, bucket, key, region" || fail "Laravel env: $L"
[[ -z "$(_aws_env_desired laravel "$KID" "$SEC" eu-south-1 "" "")" ]] && pass "Laravel: nothing attached, nothing written" || fail "Laravel empty"
grep -q '^MAIL_MAILER' <<< "$(_aws_env_desired laravel "$KID" "$SEC" eu-south-1 "" "$BK")" && fail "Laravel: mailer without mail" || pass "Laravel: storage alone leaves the mailer"
SY=$(_aws_env_desired symfony "$KID" "$SEC" eu-south-1 myapp.com "")
grep -qx "MAILER_DSN=ses+api://${KID}:wJalrXUtnFEMI%2FK7MDENG%2BbPxRfiCYEXAMPLEKEY@default?region=eu-south-1" <<< "$SY" \
    && pass "Symfony: MAILER_DSN with the secret encoded" || fail "Symfony DSN: $SY"
[[ -z "$(_aws_env_desired wp-config "$KID" "$SEC" eu-south-1 myapp.com "$BK")" ]] && pass "WordPress (wp-config.php): nothing in .env" || fail "wp-config env"
[[ "$(_aws_env_universe laravel)" == *MAIL_MAILER* && "$(_aws_env_universe symfony)" == *MAILER_DSN* ]] && pass "keys Cipi may set" || fail "universe"

echo "--- wp-config.php"
WP="${TMP}/wp-config.php"
cat > "$WP" <<'PHP'
<?php
define( 'DB_NAME', 'x' );
$table_prefix = 'wp_';

/* Add any custom values between this line and the "stop editing" line. */

/* That's all, stop editing! Happy publishing. */

if ( ! defined( 'ABSPATH' ) ) {
	define( 'ABSPATH', __DIR__ . '/' );
}
// require_once ABSPATH . 'wp-settings.php';
PHP
BLOCK=$(_aws_wp_block myapp "$KID" "$SEC" eu-south-1 myapp.com "$BK") && pass "block rendered" || fail "block render"
! _aws_wp_block myapp "$KID" "bad'secret" eu-south-1 myapp.com "$BK" >/dev/null 2>&1 && pass "a secret with a quote is refused" || fail "quote in secret accepted"
# shellcheck source=/dev/null
( source "${LIB}/object-cache.sh" 2>/dev/null; declare -f _ocache_insert ) > "${TMP}/ins.sh" 2>/dev/null
if [[ -s "${TMP}/ins.sh" ]]; then
    # shellcheck source=/dev/null
    source "${TMP}/ins.sh"
    OC_BLOCK="${BLOCK}"$'\n' _ocache_insert "$WP" "${TMP}/new.php" && pass "block inserted above \"That's all\"" || fail "insert"
    perl -0777 -ne 'exit(/BEGIN Cipi AWS.*END Cipi AWS \*\/\n\/\* That.s all/s ? 0 : 1)' "${TMP}/new.php" && pass "block placed right" || fail "block placement"
    _aws_wp_strip "${TMP}/new.php" > "${TMP}/back.php"
    cmp -s "$WP" "${TMP}/back.php" && pass "strip gives the file back byte for byte" || fail "strip"
    if command -v php >/dev/null 2>&1; then
        php -n -l "${TMP}/new.php" >/dev/null 2>&1 && pass "php -l accepts it" || fail "php -l"
        OUT=$(php -n -r 'include $argv[1]; $s = unserialize(AS3CF_SETTINGS); echo WPOSES_AWS_ACCESS_KEY_ID, "|", $s["provider"], "|", $s["bucket"], "|", $s["region"], "|", $s["secret-access-key"];' "${TMP}/new.php" 2>&1)
        [[ "$OUT" == "${KID}|aws|${BK}|eu-south-1|${SEC}" ]] && pass "WP Offload SES and Media read the right values" || fail "php read: $OUT"
    else
        echo "  (php not installed: php checks skipped)"
    fi
    printf '%s\n' "define( 'AS3CF_SETTINGS', serialize( array() ) );" >> "${TMP}/back.php"
    [[ "$(_aws_wp_conflict "${TMP}/back.php" false true)" == AS3CF_SETTINGS ]] && pass "a constant of the site's own is found" || fail "conflict detection"
    [[ -z "$(_aws_wp_conflict "${TMP}/back.php" true false)" ]] && pass "…and only for what is being attached" || fail "conflict scope"
else
    fail "object-cache.sh: _ocache_insert not found"
fi

echo "--- metadata guard"
RULES="${TMP}/before.rules"
cat > "$RULES" <<'EOF'
#
# rules.before
#
*filter
:ufw-before-input - [0:0]
:ufw-before-output - [0:0]
-A ufw-before-output -o lo -j ACCEPT
-A ufw-before-output -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT

# don't delete the 'COMMIT' line or these rules won't be processed
COMMIT
EOF
_aws_guard_insert "$RULES" "$(_aws_guard_block4)" > "${TMP}/r1" && pass "guard inserted" || fail "guard insert"
perl -0777 -ne 'exit(/--uid-owner 0 -j REJECT\n# END Cipi AWS metadata guard[^\n]*\nCOMMIT\n/ ? 0 : 1)' "${TMP}/r1" && pass "guard right before COMMIT, on lines of its own" || fail "guard placement: $(cat "${TMP}/r1")"
_aws_guard_insert "${TMP}/r1" "$(_aws_guard_block4)" > "${TMP}/r2"
cmp -s "${TMP}/r1" "${TMP}/r2" && pass "guard written once" || fail "guard not idempotent"
_aws_guard_strip "${TMP}/r1" > "${TMP}/r3"
cmp -s "$RULES" "${TMP}/r3" && pass "guard removed byte for byte" || fail "guard strip"
printf 'nothing here\n' > "${TMP}/bad.rules"
_aws_guard_insert "${TMP}/bad.rules" "$(_aws_guard_block4)" >/dev/null; [[ $? -eq 3 ]] && pass "no *filter table: refused" || fail "guard on a file without *filter"

echo "--- cipi.yml"
awk '/<<'"'"'CIPIYAMLPY'"'"'/{f=1;next} /^CIPIYAMLPY$/{f=0} f' "${LIB}/yml.sh" > "${TMP}/yamlval.py"
yv() { printf '%s\n' "$@" > "${TMP}/c.yml"; python3 -I "${TMP}/yamlval.py" "${TMP}/c.yml" myapp; }
OUT=$(yv 'version: 1' 'aws:' '  mail:' '    domain: MyApp.com' '  storage:' '    public: [avatars/, media/, avatars/]')
jq -e '.ok and .data.aws == {mail: {domain: "myapp.com"}, storage: {public: ["avatars/", "media/"]}}' <<< "$OUT" >/dev/null \
    && pass "aws.mail and aws.storage accepted, normalised" || fail "valid aws: $OUT"
OUT=$(yv 'version: 1' 'aws:' '  storage: true')
jq -e '.ok and .data.aws == {storage: {public: []}}' <<< "$OUT" >/dev/null && pass "storage: true" || fail "storage true: $OUT"
# aws.database, aws.cache and aws.queues: tests/verify-aws-data.sh. The
# engine is the server's: never a key of the file.
OUT=$(yv 'version: 1' 'aws:' '  database:' '    engine: mariadb')
jq -e '(.ok | not) and (.errors | any(test("aws.database.engine: unknown key")))' <<< "$OUT" >/dev/null \
    && pass "aws.database.engine refused (the engine is the server's)" || fail "database: $OUT"
OUT=$(yv 'version: 1' 'aws:' '  mail:' '    domain: "not a domain"')
jq -e '(.ok | not) and (.errors | any(test("aws.mail.domain")))' <<< "$OUT" >/dev/null && pass "bad domain refused" || fail "bad domain: $OUT"
OUT=$(yv 'version: 1' 'aws:' '  storage:' '    public: [../etc/]')
jq -e '(.ok | not) and (.errors | any(test("aws.storage.public")))' <<< "$OUT" >/dev/null && pass "bad prefix refused" || fail "bad prefix: $OUT"
OUT=$(yv 'version: 1' 'aws:' '  mail:' '    domain: myapp.com' '    from: x@myapp.com')
jq -e '(.ok | not) and (.errors | any(test("aws.mail.from: unknown key")))' <<< "$OUT" >/dev/null && pass "unknown key refused" || fail "unknown key: $OUT"
grep -q '_aws_yml_plan "\$app"' "${LIB}/yml.sh" && grep -q 'aws-mail|aws-storage|aws-database|aws-cache|aws-queues)' "${LIB}/yml.sh" \
    && pass "plan and apply call lib/aws.sh" || fail "yml hooks"

echo "--- command, help, completion"
grep -q 'aws)        _maybe_cmd_help aws' "${ROOT}/cipi" && pass "cipi aws dispatched" || fail "dispatch"
grep -q 'aws|ses|s3|rds|elasticache|sqs)' "${ROOT}/cipi" && grep -q 'nginx cache aws serverless smtp' "${ROOT}/cipi" && pass "help topic" || fail "help topic"
grep -q 'policy install uninstall status doctor mail storage database cache queues instances keys' "${LIB}/completion.sh" && pass "completion" || fail "completion"
# 5.32.2: one installer for the backups and for cipi aws (awscli_ensure, lib/common.sh).
grep -q 'awscli-exe-linux-${arch}.zip' "${LIB}/common.sh" && grep -q '^_ensure_awscli() { awscli_ensure || exit 1; }' "${LIB}/backup.sh" && pass "backup installs the CLI of the machine's architecture" || fail "backup CLI arch"

echo "--- the panel"
SUD="${LIB}/cipi-api-sudoers.sh"
for c in "aws status *" "aws policy --json" "aws install" "aws doctor *" "aws mail *" "aws storage *" "aws keys *"; do
    grep -qF "/usr/local/bin/cipi ${c}, " "$SUD" && pass "sudoers: cipi ${c}" || fail "sudoers misses cipi ${c}"
done
grep -qF "cipi aws uninstall" "$SUD" && fail "sudoers lets the panel uninstall AWS" || pass "sudoers: no aws uninstall"
grep -c '_aws_refuse_panel "' "${LIB}/aws.sh" | grep -qx 3 && pass "destroy (mail, storage) and uninstall refuse www-data" || fail "panel refusals"
grep -q ' public confirm ' "${LIB}/actions-ledger.sh" && pass "ledger shows --public= and --confirm=" || fail "ledger plain flags"
grep -q '^### Added — AWS: SES and S3 for an app' "${ROOT}/CHANGELOG.md" && pass "changelog" || fail "changelog"

echo ""
echo "Passed: ${PASS}  Failed: ${FAIL}"
[[ $FAIL -eq 0 ]]
