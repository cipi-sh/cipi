#!/bin/bash
# Cipi — Lambda for a Laravel app (lib/serverless.sh, serverless: in cipi.yml).
#  - The IAM policies: the boundary has what the functions need and nothing
#    of the server's; the server's Lambda policy creates roles only with the
#    boundary, passes them only to Lambda, deletes only the network it tagged,
#    and every policy fits IAM's 6144 characters.
#  - cipi.yml: serverless.mode, .web, .offload.routes, .primary accepted and
#    normalised; what does not fit the mode, previews and queues refused.
#  - The environment: secrets to SSM files (0600, never on standard output),
#    settings that are never secrets inline, Lambda's own names skipped,
#    127.0.0.1 → the private address (a URL rewritten as a secret), the ports
#    to open, Lambda's 4 KB.
#  - The package: no .git, node_modules, tests/, .env, cached config or
#    symlinks; a package's own tests kept; files readable by Lambda; Bref's
#    extensions turned on.
#  - CloudFront: the default to API Gateway with the host function, the
#    assets from S3, routes_vps and Let's Encrypt back to EC2.
#  - nginx: the location of a Lambda route passes nginx -t; through a real
#    nginx, the proxy turns requests into events and answers into responses
#    (cookies, binary bodies, Authorization), signed so that botocore agrees;
#    throttling → 503, a function error → 502, too large → 413.
#  - The hooks: nothing changes for an app without Lambda (vhost, routes,
#    deploy, rollback, push deploy, app delete, sync).
# Needs jq, python3, perl; nginx, curl and botocore for the proxy checks
# (skipped without). Run from repo root: bash tests/verify-serverless.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
PIDS=()
cleanup() { local p; for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done; rm -rf "${TMP:?}"; }
trap cleanup EXIT
for c in jq perl python3; do command -v "$c" >/dev/null 2>&1 || { echo "  ($c not installed)"; exit 1; }; done
PY="python3 -I ${LIB}/cipi-serverless.py"
PX="${LIB}/cipi-lambda-proxy.py"

echo "=== Lambda (cipi serverless) ==="
for f in "${ROOT}/cipi" "${LIB}/serverless.sh" "${LIB}/aws.sh" "${LIB}/yml.sh" "${LIB}/app.sh" "${LIB}/routes.sh" \
         "${LIB}/deploy.sh" "${LIB}/cipi-app-deploy.sh" "${LIB}/completion.sh" "${LIB}/common.sh" "${LIB}/sync.sh" \
         "${LIB}/notifications.sh" "${LIB}/cipi-api-sudoers.sh" "${LIB}/actions-ledger.sh"; do
    bash -n "$f" && pass "$(basename "$f") parses" || fail "$(basename "$f") parse"
done
python3 -m py_compile "${LIB}/cipi-serverless.py" "$PX" 2>/dev/null && pass "the Python helpers compile" || fail "py_compile"
if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -s bash -S warning -e SC1090,SC1091,SC2154,SC2034 "${LIB}/serverless.sh" >/dev/null 2>&1 \
        && pass "serverless.sh: shellcheck, warnings and errors" || fail "shellcheck serverless.sh"
fi

# lib/serverless.sh with what it needs of common.sh, in a sandbox.
CIPI_CONFIG="${TMP}/etc"; CIPI_LIB="$LIB"; mkdir -p "$CIPI_CONFIG"
GREEN=""; RED=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
error() { echo "ERROR: $*" >&2; }; warn() { :; }; info() { :; }; step() { :; }; success() { :; }
vault_read() { [[ -f "${CIPI_CONFIG}/$1" ]] && cat "${CIPI_CONFIG}/$1" || echo '{}'; }
vault_write() { cat > "${CIPI_CONFIG}/$1"; }
ensure_apps_json_api_access() { :; }
# shellcheck source=/dev/null
source "${LIB}/serverless.sh" || { fail "serverless.sh does not load"; exit 1; }
pass "serverless.sh loads (with aws.sh)"

echo "--- IAM policies"
ACCT=123456789012
B=$(_aws_policy_boundary); L=$(_aws_policy_server_lambda "$ACCT" i-0123456789abcdef0)
for n in _aws_policy_boundary "_aws_policy_server $ACCT" "_aws_policy_server_lambda $ACCT i-0123456789abcdef0"; do
    c=$($n | jq -c . | tr -d ' \n\t' | wc -c)
    (( c <= 6144 )) && pass "${n%% *}: ${c} characters, within IAM's 6144" || fail "${n%% *} is ${c} characters"
done
jq -e '[.Statement[].Sid] | index("LambdaLogs") and index("LambdaNetwork") and index("LambdaSecrets") and index("LambdaSecretsKey") and index("LambdaInvoke")' <<< "$B" >/dev/null \
    && pass "boundary: the statements the functions and the proxy need" || fail "boundary Lambda statements"
jq -e '.Statement[] | select(.Sid == "LambdaSecrets") | .Resource == "arn:aws:ssm:*:*:parameter/cipi/*"' <<< "$B" >/dev/null \
    && pass "boundary: parameters under /cipi/ only" || fail "boundary SSM resource"
jq -e '.Statement[] | select(.Sid == "LambdaSecretsKey") | .Condition.StringLike["kms:ViaService"] == "ssm.*.amazonaws.com"' <<< "$B" >/dev/null \
    && pass "boundary: KMS only through SSM" || fail "boundary KMS condition"
jq -e '.Statement[] | select(.Sid == "LambdaInvoke") | .Action == ["lambda:InvokeFunction"] and .Resource == "arn:aws:lambda:*:*:function:cipi-*"' <<< "$B" >/dev/null \
    && pass "boundary: invoking cipi-* functions only" || fail "boundary invoke"
jq -e '[.Statement[].Action[]] | all(startswith("iam:") | not) and all(startswith("lambda:Create") | not)' <<< "$B" >/dev/null \
    && pass "boundary: no IAM, no creating functions" || fail "boundary grants too much"
jq -e --arg b "arn:aws:iam::${ACCT}:policy/cipi-app-boundary" '.Statement[] | select(.Action == ["iam:CreateRole"]) | .Condition.StringEquals["iam:PermissionsBoundary"] == $b' <<< "$L" >/dev/null \
    && pass "server: roles created only with the boundary" || fail "CreateRole condition"
jq -e '.Statement[] | select(.Action == ["iam:PassRole"]) | .Condition.StringEquals["iam:PassedToService"] == "lambda.amazonaws.com"' <<< "$L" >/dev/null \
    && pass "server: roles passed to Lambda only" || fail "PassRole condition"
jq -e '[.Statement[] | select(.Effect == "Deny") | .Action[]] | index("iam:PutRolePermissionsBoundary") and index("iam:DeleteRolePermissionsBoundary") and index("iam:AttachRolePolicy") and index("iam:UpdateAssumeRolePolicy")' <<< "$L" >/dev/null \
    && pass "server: a role's boundary, policies and trust cannot be changed" || fail "role deny"
jq -e --arg a "$ACCT" '[.Statement[] | select(.Effect == "Allow") | select(.Action[] | startswith("iam:")) | .Resource]
    | all(. == ("arn:aws:iam::" + $a + ":role/cipi/*") or endswith(":policy/cipi-app-boundary"))' <<< "$L" >/dev/null \
    && pass "server: IAM only on /cipi/ roles (and reading the boundary)" || fail "IAM resources"
jq -e '.Statement[] | select(.Sid == "Functions") | .Resource | endswith(":function:cipi-*")' <<< "$L" >/dev/null \
    && pass "server: functions named cipi-* only" || fail "function resources"
jq -e '.Statement[] | select(.Sid == "NetworkDeleteOwn") | .Condition.StringLike["ec2:ResourceTag/cipi:server"] == "i-*"' <<< "$L" >/dev/null \
    && pass "server: deletes only network resources Cipi tagged" || fail "network delete condition"
jq -e '.Statement[] | select(.Sid == "TagWhatIsCreated") | .Condition.StringEquals["ec2:CreateAction"] | length == 5' <<< "$L" >/dev/null \
    && pass "server: tags only what it creates" || fail "CreateTags condition"
jq -e '.Statement[] | select(.Sid == "ThisInstance") | .Resource[0] | endswith(":instance/i-0123456789abcdef0")' <<< "$L" >/dev/null \
    && pass "server: modifies this instance only" || fail "instance resource"
jq -e '.Statement[] | select(.Sid == "Parameters") | .Resource | endswith(":parameter/cipi/*")' <<< "$L" >/dev/null \
    && pass "server: parameters under /cipi/ only" || fail "SSM resources"

echo "--- cipi.yml"
awk '/<<'"'"'CIPIYAMLPY'"'"'/{f=1;next} /^CIPIYAMLPY$/{f=0} f' "${LIB}/yml.sh" > "${TMP}/yamlval.py"
yv() { printf '%s\n' "$@" > "${TMP}/c.yml"; python3 -I "${TMP}/yamlval.py" "${TMP}/c.yml" myapp; }
OUT=$(yv 'version: 1' 'serverless:' '  mode: offload' '  runtime: bref' '  web:' '    memory: 2048' '    timeout: 120' '    concurrency: 20' '  offload:' '    routes:' '      - /pdf/' '      - /exports/' '      - /pdf/')
jq -e '.ok and .data.serverless == {mode: "offload", web: {memory: 2048, timeout: 120, concurrency: 20}, offload: {routes: ["/pdf/", "/exports/"]}}' <<< "$OUT" >/dev/null \
    && pass "offload accepted, routes deduplicated" || fail "offload: $OUT"
OUT=$(yv 'version: 1' 'serverless:' '  mode: primary' '  primary:' '    assets:' '      - build' '      - favicon.ico' '    routes_vps:' '      - /exports/' '    origin: Origin.Example.com')
jq -e '.ok and .data.serverless == {mode: "primary", primary: {assets: ["build", "favicon.ico"], routes_vps: ["/exports/"], origin: "origin.example.com"}}' <<< "$OUT" >/dev/null \
    && pass "primary accepted" || fail "primary: $OUT"
OUT=$(yv 'version: 1' 'serverless: false')
jq -e '.ok and .data.serverless == {disabled: true}' <<< "$OUT" >/dev/null && pass "serverless: false turns it off" || fail "false: $OUT"
OUT=$(yv 'version: 1' 'serverless: true')
jq -e '(.ok | not) and (.errors | any(test("^serverless: true is not enough")))' <<< "$OUT" >/dev/null && pass "serverless: true refused" || fail "true: $OUT"
OUT=$(yv 'version: 1' 'serverless:' '  mode: offload')
jq -e '(.ok | not) and (.errors | any(test("serverless.offload")))' <<< "$OUT" >/dev/null && pass "offload without routes refused" || fail "no routes: $OUT"
OUT=$(yv 'version: 1' 'serverless:' '  mode: primary' '  web:' '    timeout: 60')
jq -e '(.ok | not) and (.errors | any(test("serverless.web.timeout: must be between 1 and 28")))' <<< "$OUT" >/dev/null \
    && pass "primary: timeout above 28 refused (API Gateway)" || fail "primary timeout: $OUT"
OUT=$(yv 'version: 1' 'serverless:' '  mode: offload' '  web:' '    timeout: 900' '  offload:' '    routes:' '      - /a/')
jq -e '.ok' <<< "$OUT" >/dev/null && pass "offload: 900 seconds accepted" || fail "offload 900: $OUT"
OUT=$(yv 'version: 1' 'serverless:' '  mode: offload' '  offload:' '    routes:' '      - /pdf' '      - /' '      - /a/../b/' '      - /.well-known/x/')
jq -e '(.ok | not) and ([.errors[] | select(test("serverless.offload.routes"))] | length == 4)' <<< "$OUT" >/dev/null \
    && pass "bad prefixes refused (/pdf, /, .., .well-known)" || fail "bad prefixes: $OUT"
OUT=$(yv 'version: 1' 'serverless:' '  mode: offload' '  primary:' '    assets:' '      - build' '  offload:' '    routes:' '      - /a/')
jq -e '(.ok | not) and (.errors | any(test("serverless.primary: only with mode: primary")))' <<< "$OUT" >/dev/null \
    && pass "primary: settings refused in offload mode" || fail "mixed modes: $OUT"
OUT=$(yv 'version: 1' 'serverless:' '  mode: offload' '  previews: true' '  queues:' '    - queue: pdf' '  offload:' '    routes:' '      - /a/')
jq -e '(.ok | not) and (.errors | any(test("serverless.previews: not available yet"))) and (.errors | any(test("serverless.queues: not available yet")))' <<< "$OUT" >/dev/null \
    && pass "previews and queues refused, not skipped" || fail "later phases: $OUT"
OUT=$(yv 'version: 1' 'serverless:' '  mode: offload' '  runtime: container' '  offload:' '    routes:' '      - /a/')
jq -e '(.ok | not) and (.errors | any(test("serverless.runtime")))' <<< "$OUT" >/dev/null && pass "runtime: container refused" || fail "runtime: $OUT"
grep -q '_sls_yml_plan "\$app"' "${LIB}/yml.sh" && grep -q '        serverless)' "${LIB}/yml.sh" \
    && pass "plan and apply call lib/serverless.sh" || fail "yml hooks"

echo "--- the plan"
_YML_ACTIONS=(); _YML_BLOCKERS=()
app_kind() { echo laravel; }; _aws_installed() { return 0; }
jq -n '{shop: {domain: "shop.example.com", serverless: {mode: "offload", memory: 1024, timeout: 30, concurrency: 10, routes: ["/exports/", "/pdf/"], version: "3"}}}' > "${CIPI_CONFIG}/apps.json"
_sls_yml_plan shop '{"mode":"offload","offload":{"routes":["/pdf/","/exports/"]}}'
(( ${#_YML_ACTIONS[@]} == 0 )) && pass "same settings, routes in another order: nothing to do" || fail "plan not idempotent: ${_YML_ACTIONS[*]}"
_sls_yml_plan shop '{"mode":"offload","web":{"memory":2048},"offload":{"routes":["/pdf/","/exports/"]}}'
[[ "${_YML_ACTIONS[0]:-}" == serverless\|enable:* && "${_YML_ACTIONS[0]}" == *"2048 MB"* ]] && pass "memory changed: one enable action" || fail "plan change: ${_YML_ACTIONS[*]}"
W=$(printf '%s' "${_YML_ACTIONS[0]}" | cut -d'|' -f2 | cut -d: -f2- | base64 -d)
jq -e '.memory == 2048 and .routes == ["/exports/", "/pdf/"] and .timeout == 30' <<< "$W" >/dev/null && pass "the action carries the settings" || fail "action payload: $W"
_YML_ACTIONS=()
_sls_yml_plan shop '{"disabled":true}'
[[ "${_YML_ACTIONS[0]:-}" == "serverless|disable:|"* ]] && pass "serverless: false → disable" || fail "disable plan: ${_YML_ACTIONS[*]}"
_YML_ACTIONS=()
jq '.shop.serverless.primary = {live: true} | .shop.serverless.mode = "primary"' "${CIPI_CONFIG}/apps.json" > "${TMP}/a" && mv "${TMP}/a" "${CIPI_CONFIG}/apps.json"
_sls_yml_plan shop '{"disabled":true}'
(( ${#_YML_ACTIONS[@]} == 0 )) && [[ "${_YML_BLOCKERS[*]}" == *"failback"* ]] && pass "cut over: off is blocked until failback" || fail "live disable: ${_YML_ACTIONS[*]} / ${_YML_BLOCKERS[*]}"
unset -f app_kind _aws_installed

echo "--- the environment"
SPEC=$(jq -n '{values: {APP_NAME: "Shop", APP_ENV: "production", APP_KEY: "base64:SECRETKEY", DB_CONNECTION: "mysql", DB_HOST: "127.0.0.1",
    DB_PORT: "3306", DB_PASSWORD: "dbpass", REDIS_HOST: "127.0.0.1", REDIS_PORT: "6401", REDIS_PASSWORD: "rpass", MAIL_MAILER: "ses",
    MAIL_HOST: "127.0.0.1", DB_URL: "mysql://shop:dbpass@127.0.0.1:3306/shop", AWS_ACCESS_KEY_ID: "AKIA", AWS_SECRET_ACCESS_KEY: "x",
    AWS_DEFAULT_REGION: "eu-south-1", AWS_BUCKET: "cipi-shop-1", EMPTY: "", "_X": "y", STRIPE_SECRET: "sk_live_1"},
    prefix: "/cipi/shop/", private_ip: "172.31.5.10", previous: {"/cipi/shop/OLD": "x"},
    fixed: {LOG_CHANNEL: "stderr", BREF_RUNTIME: "Bref\\FpmRuntime\\Main", BREF_BINARY_RESPONSES: "1", CIPI_RELEASE: "7"}}')
D="${TMP}/env"; P=$($PY env-plan "$D" <<< "$SPEC")
V=$(jq -c .variables <<< "$P")
jq -e '.APP_KEY == "bref-ssm:/cipi/shop/APP_KEY" and .DB_PASSWORD == "bref-ssm:/cipi/shop/DB_PASSWORD" and .STRIPE_SECRET == "bref-ssm:/cipi/shop/STRIPE_SECRET"' <<< "$V" >/dev/null \
    && pass "secrets: references to SSM" || fail "refs: $V"
jq -e '.APP_ENV == "production" and .APP_NAME == "Shop" and .DB_CONNECTION == "mysql" and .EMPTY == ""' <<< "$V" >/dev/null \
    && pass "settings that are never secrets, and empty values: inline" || fail "inline: $V"
jq -e '.DB_HOST == "172.31.5.10" and .REDIS_HOST == "172.31.5.10" and .MAIL_HOST == "bref-ssm:/cipi/shop/MAIL_HOST"' <<< "$V" >/dev/null \
    && pass "127.0.0.1 → the private address (MAIL_HOST only for the smtp mailer)" || fail "localize: $V"
jq -e '(has("AWS_ACCESS_KEY_ID") or has("AWS_SECRET_ACCESS_KEY") or has("AWS_DEFAULT_REGION") or has("_X")) | not' <<< "$V" >/dev/null \
    && pass "Lambda's own names and invalid names left out" || fail "reserved: $V"
jq -e '.LOG_CHANNEL == "stderr" and .BREF_BINARY_RESPONSES == "1" and .BREF_RUNTIME == "Bref\\FpmRuntime\\Main" and (.CIPI_ENV_REVISION | length == 16)' <<< "$V" >/dev/null \
    && pass "Cipi's own settings" || fail "fixed: $V"
jq -e '.ports == [3306, 6401] and .delete == ["/cipi/shop/OLD"] and .fits' <<< "$P" >/dev/null && pass "ports to open, a parameter to delete, within 4 KB" || fail "plan: $(jq -c 'del(.variables)' <<< "$P")"
grep -q 'SECRETKEY\|dbpass\|sk_live_1\|rpass' <<< "$P" && fail "a secret on standard output" || pass "no secret on standard output"
F=$(grep -l '"/cipi/shop/DB_URL"' "$D"/*.json)
jq -e '.Value == "mysql://shop:dbpass@172.31.5.10:3306/shop" and .Type == "SecureString" and .Overwrite' "$F" >/dev/null \
    && pass "DB_URL rewritten, kept a secret" || fail "DB_URL: $(cat "$F")"
[[ "$(stat -c %a "$F")" == 600 && "$(stat -c %a "$D")" == 700 ]] && pass "parameter files 0600 in a 0700 folder" || fail "modes $(stat -c %a "$F") $(stat -c %a "$D")"
H=$(jq -c .hashes <<< "$P")
P2=$($PY env-plan "${TMP}/env2" <<< "$(jq --argjson h "$H" '.previous = $h' <<< "$SPEC")")
jq -e '.put == [] and .delete == [] and .variables.CIPI_ENV_REVISION == $r' --arg r "$(jq -r .variables.CIPI_ENV_REVISION <<< "$P")" <<< "$P2" >/dev/null \
    && pass "nothing changed: nothing written, same revision" || fail "idempotent env: $(jq -c '{put, delete}' <<< "$P2")"
P3=$($PY env-plan "${TMP}/env3" <<< "$(jq --argjson h "$H" '.previous = $h | .values.APP_KEY = "base64:NEW"' <<< "$SPEC")")
jq -e '.put_names == ["/cipi/shop/APP_KEY"] and .variables.CIPI_ENV_REVISION != $r' --arg r "$(jq -r .variables.CIPI_ENV_REVISION <<< "$P")" <<< "$P3" >/dev/null \
    && pass "one secret changed: that one written, a new revision" || fail "changed env: $(jq -c '{put_names}' <<< "$P3")"
BIG=$(jq -n '{values: ([range(0; 120)] | map({key: ("SOME_LONG_SETTING_NAME_\(.)"), value: "v"}) | from_entries), prefix: "/cipi/averylongappname/", private_ip: "10.0.0.1"}')
jq -e '(.fits | not) and (.biggest | length == 5)' <<< "$($PY env-plan "${TMP}/env4" <<< "$BIG")" >/dev/null \
    && pass "over Lambda's 4 KB: refused, with the largest names" || fail "4 KB"
P5=$($PY env-plan "${TMP}/env5" <<< '{"values":{"DB_CONNECTION":"pgsql","DB_HOST":"localhost","DB_SOCKET":"/run/pg.sock","REDIS_URL":"redis://:pw@127.0.0.1:6402"},"prefix":"/cipi/a/","private_ip":"10.0.0.9"}')
jq -e '.ports == [5432, 6402] and .variables.DB_HOST == "10.0.0.9" and .variables.DB_SOCKET == ""' <<< "$P5" >/dev/null \
    && pass "PostgreSQL's port, the socket emptied, a REDIS_URL's port" || fail "pgsql: $(jq -c '{ports, variables}' <<< "$P5")"

echo "--- the package"
R="${TMP}/rel"; mkdir -p "$R"/{.git,node_modules/x,tests/Unit,vendor/acme/lib/tests,vendor/bin,bootstrap/cache,public/build,storage-real,app}
echo k > "$R/.git/HEAD"; echo m > "$R/node_modules/x/i.js"; echo t > "$R/tests/Unit/T.php"; echo v > "$R/vendor/acme/lib/tests/Fixture.php"
echo '<?php' > "$R/app/A.php"; printf '#!/usr/bin/env php\n<?php\n' > "$R/artisan"; chmod 755 "$R/artisan"; chmod 600 "$R/app/A.php"
echo cfg > "$R/bootstrap/cache/config.php"; echo pk > "$R/bootstrap/cache/packages.php"; echo SECRET=1 > "${TMP}/env.real"
ln -s "${TMP}/env.real" "$R/.env"; ln -s "$R/storage-real" "$R/storage"; ln -s ../storage/app/public "$R/public/storage"; echo e > "$R/.env.example"
echo 'a' > "$R/public/build/app.js"; ln -s ../acme/lib/x "$R/vendor/bin/x"
PK=$($PY package "$R" "${TMP}/p.zip" --ext intl,redis)
python3 - "${TMP}/p.zip" > "${TMP}/zip.txt" <<'PYZ'
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
for i in z.infolist():
    print("%s %o" % (i.filename, (i.external_attr >> 16) & 0o777))
print("INI " + z.read("php/conf.d/zz-cipi.ini").decode().replace("\n", "|"))
PYZ
grep -qE '^(\.git/|node_modules/|tests/|\.env |storage|public/storage|vendor/bin/x|bootstrap/cache/config\.php)' "${TMP}/zip.txt" \
    && fail "the package has what it should not: $(grep -E '^(\.git/|node_modules/|tests/|\.env |storage|public/storage|vendor/bin/x|bootstrap/cache/config\.php)' "${TMP}/zip.txt" | tr '\n' ' ')" \
    || pass "no .git, node_modules, tests/, .env, storage, symlinks, cached config"
grep -qx 'vendor/acme/lib/tests/Fixture.php 644' "${TMP}/zip.txt" && grep -qx 'bootstrap/cache/packages.php 644' "${TMP}/zip.txt" && grep -qx '.env.example 644' "${TMP}/zip.txt" \
    && pass "a package's own tests, packages.php and .env.example kept" || fail "kept files: $(cat "${TMP}/zip.txt")"
grep -qx 'artisan 755' "${TMP}/zip.txt" && grep -qx 'app/A.php 644' "${TMP}/zip.txt" && pass "files readable by Lambda (0644, 0755)" || fail "modes"
grep -q '^INI .*extension=intl|extension=redis|' "${TMP}/zip.txt" && pass "Bref's extensions turned on in php/conf.d" || fail "ini: $(grep INI "${TMP}/zip.txt")"
jq -e '.symlinks_count == 4' <<< "$PK" >/dev/null && pass "the symlinks left out are counted" || fail "symlinks: $PK"

echo "--- extensions and layers"
mkdir -p "$R/vendor/bref/bref"
cat > "$R/composer.lock" <<'J'
{"packages": [{"name": "filament/support", "version": "v3.2.0", "require": {"ext-intl": "*", "php": "^8.1"}}, {"name": "bref/bref", "version": "3.0.2"}]}
J
echo '{"require": {"php": "^8.2"}}' > "$R/composer.json"
[[ "$(_sls_extensions "$R" '{"REDIS_HOST":"127.0.0.1"}')" == "intl,redis" ]] && pass "intl for a package that needs it, redis for phpredis" || fail "ext: $(_sls_extensions "$R" '{"REDIS_HOST":"127.0.0.1"}')"
[[ "$(_sls_extensions "$R" '{"REDIS_HOST":"127.0.0.1","REDIS_CLIENT":"predis"}')" == "intl" ]] && pass "predis: no redis extension" || fail "predis"
jq -n '{"php-84": {"eu-south-1": 26}, "arm-php-84": {"eu-south-1": 27}}' > "$R/vendor/bref/bref/layers.json"
_aws_region() { echo eu-south-1; }
[[ "$(_sls_layer "$R" 8.4 x86_64)" == "arn:aws:lambda:eu-south-1:873528684822:layer:php-84:26" ]] && pass "x86_64 layer from layers.json" || fail "layer: $(_sls_layer "$R" 8.4 x86_64)"
[[ "$(_sls_layer "$R" 8.4 arm64)" == "arn:aws:lambda:eu-south-1:873528684822:layer:arm-php-84:27" ]] && pass "arm64 layer" || fail "arm layer"
_sls_layer "$R" 8.3 x86_64 >/dev/null && fail "a PHP without a layer gave one" || pass "no layer for that PHP: refused"
unset -f _aws_region
# Which PHP Bref has is Bref's to say: its layers.json, not a list in Cipi.
_sls_php_ok 8.4 "$R" && ! _sls_php_ok 8.3 "$R" && pass "PHP: what the release's layers.json has" || fail "php vs layers.json"
jq -n '{"php-86": {"eu-south-1": 1}}' > "${TMP}/layers86.json"; mkdir -p "${TMP}/r86/vendor/bref/bref"; cp "${TMP}/layers86.json" "${TMP}/r86/vendor/bref/bref/layers.json"
_sls_php_ok 8.6 "${TMP}/r86" && pass "a new PHP works once Bref ships its layer" || fail "php 8.6 with a layer"
_sls_php_ok 8.5 "" && ! _sls_php_ok 8.1 "" && ! _sls_php_ok 7.4 "" && ! _sls_php_ok "" "" \
    && pass "no release yet: 8.2 or later" || fail "php without a release"
PR=$(_sls_code_problems shop "$R")
grep -q 'bref/laravel-bridge is not installed' <<< "$PR" && grep -q 'bref/secrets-loader' <<< "$PR" && ! grep -q 'bref/bref' <<< "$(head -1 <<< "$PR")" \
    && pass "the packages missing, with the command" || fail "problems: $PR"
jq '.packages[1].version = "2.3.1"' "$R/composer.lock" > "${TMP}/l" && mv "${TMP}/l" "$R/composer.lock"
grep -q 'Cipi deploys Bref 3' <<< "$(_sls_code_problems shop "$R")" && pass "Bref 2 refused" || fail "bref 2"

echo "--- CloudFront"
CF=$($PY cf-config <<< '{"app":"shop","instance":"i-0abc","caller":"c1","aliases":["shop.example.com","www.shop.example.com"],
  "cert_arn":"arn:aws:acm:us-east-1:1:certificate/x","api_domain":"abc.execute-api.eu-south-1.amazonaws.com",
  "bucket_domain":"cipi-lambda-1.s3.eu-south-1.amazonaws.com","oac_id":"OAC1","origin_path":"/assets/shop",
  "ec2_domain":"ec2-1.compute.amazonaws.com","function_arn":"arn:aws:cloudfront::1:function/cipi-shop-host",
  "assets":[{"path":"build","dir":true},{"path":"favicon.ico","dir":false}],"routes_vps":["/exports/"]}')
DC=$(jq -c .DistributionConfig <<< "$CF")
jq -e '.DefaultCacheBehavior | .TargetOriginId == "lambda" and .OriginRequestPolicyId == "b689b0a8-53d0-40ab-baf2-68738e2966ac"
    and .CachePolicyId == "4135ea2d-6df8-44a3-9df3-4b5a84be39ad" and .FunctionAssociations.Items[0].EventType == "viewer-request"
    and .AllowedMethods.Quantity == 7' <<< "$DC" >/dev/null \
    && pass "default: API Gateway, no cache, every header but Host, the host function" || fail "default behavior"
jq -e '[.CacheBehaviors.Items[] | {p: .PathPattern, o: .TargetOriginId}] == [{p: "/.well-known/acme-challenge/*", o: "ec2-http"}, {p: "/exports/*", o: "ec2"}, {p: "/build/*", o: "assets"}, {p: "/favicon.ico", o: "assets"}]' <<< "$DC" >/dev/null \
    && pass "Let's Encrypt and routes_vps to EC2, assets to S3" || fail "behaviors: $(jq -c '[.CacheBehaviors.Items[] | .PathPattern]' <<< "$DC")"
jq -e '(.CacheBehaviors.Items[] | select(.TargetOriginId == "ec2") | .OriginRequestPolicyId == "216adef6-5c7f-47e4-b989-5492eafa07d3")
    and (.CacheBehaviors.Items[0].ViewerProtocolPolicy == "allow-all")' <<< "$DC" >/dev/null \
    && pass "EC2 gets the viewer's Host (its certificate); ACME over plain HTTP" || fail "ec2 behaviors"
jq -e '(.Origins.Items[] | select(.Id == "assets") | .OriginAccessControlId == "OAC1" and .OriginPath == "/assets/shop")
    and (.Origins.Items[] | select(.Id == "ec2-http") | .CustomOriginConfig.OriginProtocolPolicy == "http-only")
    and .ViewerCertificate.MinimumProtocolVersion == "TLSv1.2_2021" and .Aliases.Quantity == 2 and .Origins.Quantity == 4' <<< "$DC" >/dev/null \
    && pass "origins, certificate, aliases" || fail "origins"
jq -e '[.Tags.Items[].Key] == ["cipi:server", "cipi:app"]' <<< "$CF" >/dev/null && pass "tagged" || fail "tags"

echo "--- eject"
EJ=$($PY eject <<< '{"app":"shop","service":"cipi-shop","region":"eu-south-1","arch":"x86_64","env":{"APP_KEY":"bref-ssm:/cipi/shop/APP_KEY","APP_ENV":"production"},
  "security_group":"sg-1","subnet":"subnet-1","statements":[{"Effect":"Allow","Action":["ssm:GetParameters"],"Resource":"arn:aws:ssm:eu-south-1:1:parameter/cipi/shop/*"}],
  "php":"8.4","memory":1024,"timeout":30,"concurrency":10,"mode":"offload","routes":["/pdf/"]}')
grep -q '^    runtime: php-84-fpm$' <<< "$EJ" && grep -q '^    APP_KEY: "bref-ssm:/cipi/shop/APP_KEY"$' <<< "$EJ" && grep -q '^  - ./vendor/bref/bref$' <<< "$EJ" \
    && grep -q 'reservedConcurrency: 10' <<< "$EJ" && pass "serverless.yml for plain Bref" || fail "eject: $EJ"
if python3 -c 'import yaml' 2>/dev/null; then
    python3 -c 'import sys, yaml; d = yaml.safe_load(sys.stdin); assert d["functions"]["web"]["handler"] == "public/index.php"' <<< "$EJ" \
        && pass "eject: valid YAML" || fail "eject YAML"
fi

echo "--- nginx"
jq -n '{shop: {domain: "shop.example.com", serverless: {mode: "offload", timeout: 60, routes: ["/pdf/", "/exports/"], version: "4"}},
        off: {domain: "off.example.com", serverless: {mode: "offload", timeout: 60, routes: ["/pdf/"]}},
        plain: {domain: "plain.example.com"}}' > "${CIPI_CONFIG}/apps.json"
NB=$(serverless_nginx_blocks shop '        auth_basic "Restricted";
')
[[ "$(grep -c 'location ^~ ' <<< "$NB")" == 2 ]] && grep -q 'proxy_set_header X-Cipi-Lambda shop;' <<< "$NB" && grep -q 'proxy_read_timeout 75s;' <<< "$NB" \
    && grep -q 'auth_basic "Restricted";' <<< "$NB" && grep -q 'proxy_pass http://unix:/run/cipi-lambda.sock:;' <<< "$NB" \
    && pass "one location per route, the app named by nginx, basic auth kept, timeout above the function's" || fail "blocks: $NB"
[[ -z "$(serverless_nginx_blocks off "")" ]] && pass "no version live yet: no location" || fail "routes before a version"
[[ -z "$(serverless_nginx_blocks plain "")" ]] && pass "an app without Lambda: nothing" || fail "plain app"
grep -q "jq -e --arg a \"\$app\" '(.\[\$a\].serverless.routes // \[\]) | length > 0'" "${LIB}/app.sh" \
    && grep -q 'route_blocks+="${lambda_blocks}"' "${LIB}/app.sh" && pass "vhost: serverless.sh read only for an app with Lambda routes" || fail "vhost hook"
grep -q "runs on AWS Lambda too — sudo cipi serverless disable" "${LIB}/app.sh" && pass "app delete: refused while on Lambda" || fail "app delete guard"

if command -v nginx >/dev/null 2>&1; then
    NG="${TMP}/ng"; mkdir -p "$NG/logs"
    SOCK="${TMP}/proxy.sock"
    {
        # The workers reach the socket in this test's private folder as root.
        [[ "$(id -u)" == 0 ]] && echo "user root;"
        echo "pid ${NG}/nginx.pid; error_log ${NG}/logs/error.log; events {}"
        echo "http { access_log off; client_body_temp_path ${NG}; proxy_temp_path ${NG}; fastcgi_temp_path ${NG}; uwsgi_temp_path ${NG}; scgi_temp_path ${NG};"
        echo "  server { listen 127.0.0.1:18087; server_name shop.example.com;"
        echo "    location / { return 200 'ec2\n'; }"
        serverless_nginx_blocks shop ""
        echo "  }"
        echo "}"
    } > "$NG/nginx.conf"
    # serverless_nginx_blocks reads SLS_SOCK, a readonly set when the file was sourced.
    sed -i "s#unix:/run/cipi-lambda.sock:#unix:${SOCK}:#" "$NG/nginx.conf"
    nginx -t -p "$NG" -c "$NG/nginx.conf" >/dev/null 2>&1 && pass "nginx -t accepts the Lambda locations" || fail "nginx -t: $(nginx -t -p "$NG" -c "$NG/nginx.conf" 2>&1 | tail -2)"
fi

echo "--- the proxy"
python3 -I "$PX" event --method GET --path /up --host shop.example.com --query 'a=1' > "${TMP}/ev.json"
jq -e '.version == "2.0" and .rawPath == "/up" and .rawQueryString == "a=1" and .headers.host == "shop.example.com"
    and .headers["x-forwarded-proto"] == "https" and .requestContext.http.method == "GET" and (has("body") | not)' "${TMP}/ev.json" >/dev/null \
    && pass "the health event: API Gateway's format 2.0" || fail "event: $(cat "${TMP}/ev.json")"
echo '{"statusCode":302,"headers":{},"body":""}' > "${TMP}/r.json"
[[ "$(python3 -I "$PX" check "${TMP}/r.json" --expect lt500)" == 302 ]] && pass "check: 302 is below 500" || fail "check lt500"
python3 -I "$PX" check "${TMP}/r.json" --expect 200 >/dev/null && fail "check: 302 is not 200" || pass "check: 302 is not the 200 expected"

if command -v curl >/dev/null 2>&1 && python3 -c 'import botocore' 2>/dev/null; then
    # A Lambda API that checks every signature with botocore and answers as Bref.
    cat > "${TMP}/lambda.py" <<'PYL'
import base64, json, sys, http.server, datetime
from botocore.auth import SigV4Auth
from botocore.awsrequest import AWSRequest
from botocore.credentials import Credentials
import unittest.mock as m
port, log = int(sys.argv[1]), sys.argv[2]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        amz = self.headers["X-Amz-Date"]
        now = datetime.datetime.strptime(amz, "%Y%m%dT%H%M%SZ")
        req = AWSRequest(method="POST", url="http://%s%s" % (self.headers["Host"], self.path), data=body,
                         headers={"X-Amz-Content-Sha256": self.headers["X-Amz-Content-Sha256"]})
        with m.patch("botocore.auth.datetime.datetime") as dt:
            dt.now.return_value = now; dt.utcnow.return_value = now; dt.strptime = datetime.datetime.strptime
            SigV4Auth(Credentials("AKIDTEST", "secretTEST"), "lambda", "eu-south-1").add_auth(req)
        ok = req.headers["Authorization"] == self.headers["Authorization"]
        ev = json.loads(body)
        with open(log, "a") as f:
            f.write(json.dumps({"sig_ok": ok, "path": self.path, "event": ev}) + "\n")
        if not ok:
            self.send_response(403); self.end_headers(); self.wfile.write(b'{"message":"bad signature"}'); return
        p = ev["rawPath"]
        if p == "/pdf/slow-throttle/":
            self.send_response(429); self.send_header("Content-Length", "2"); self.end_headers(); self.wfile.write(b"{}"); return
        if p == "/pdf/crash/":
            out = json.dumps({"errorMessage": "boom"}).encode()
            self.send_response(200); self.send_header("X-Amz-Function-Error", "Unhandled"); self.send_header("Content-Length", str(len(out))); self.end_headers(); self.wfile.write(out); return
        rb = base64.b64decode(ev.get("body", "")) if ev.get("isBase64Encoded") else b""
        info = {"method": ev["requestContext"]["http"]["method"], "path": p, "query": ev["rawQueryString"],
                "host": ev["headers"].get("host"), "auth": ev["headers"].get("authorization"),
                "cipi": [k for k in ev["headers"] if k.startswith("x-cipi")], "cookies": ev.get("cookies", []),
                "xff": ev["headers"].get("x-forwarded-for"), "proto": ev["headers"].get("x-forwarded-proto"),
                "ip": ev["requestContext"]["http"]["sourceIp"], "body_len": len(rb), "body_sha": __import__("hashlib").sha256(rb).hexdigest()}
        if p == "/pdf/binary/":
            res = {"statusCode": 200, "headers": {"Content-Type": "application/pdf"}, "isBase64Encoded": True,
                   "body": base64.b64encode(bytes(range(256)) * 4).decode()}
        else:
            res = {"statusCode": 201, "headers": {"Content-Type": "application/json", "X-App": "yes"},
                   "cookies": ["a=1; Path=/", "b=2; Path=/; HttpOnly"], "isBase64Encoded": True,
                   "body": base64.b64encode(json.dumps(info).encode()).decode()}
        out = json.dumps(res).encode()
        self.send_response(200); self.send_header("X-Amz-Executed-Version", "7"); self.send_header("Content-Length", str(len(out))); self.end_headers(); self.wfile.write(out)
http.server.ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
PYL
    python3 "${TMP}/lambda.py" 18099 "${TMP}/lambda.log" & PIDS+=($!)
    jq -n '{region: "eu-south-1", endpoint: "http://127.0.0.1:18099", apps: {shop: {function: "cipi-shop-web", qualifier: "live", timeout: 5}}}' > "${TMP}/functions.json"
    jq -n '{access_key_id: "AKIDTEST", secret_access_key: "secretTEST"}' > "${TMP}/credentials"
    python3 -I "$PX" serve --socket "${TMP}/proxy.sock" --config "${TMP}/functions.json" --credentials "${TMP}/credentials" 2> "${TMP}/proxy.log" & PIDS+=($!)
    for _ in $(seq 1 100); do
        [[ -S "${TMP}/proxy.sock" ]] && python3 -c 'import socket; socket.create_connection(("127.0.0.1", 18099), 1)' 2>/dev/null && break
        sleep 0.1
    done
    U=(curl -s --unix-socket "${TMP}/proxy.sock" -H 'Host: shop.example.com' -H 'X-Cipi-Lambda: shop' -H 'X-Real-IP: 198.51.100.7')
    R1=$("${U[@]}" -D "${TMP}/h1" -X POST -H 'Authorization: Bearer app-token' -H 'Cookie: s=abc; t=def' --data-binary 'hello=world' 'http://x/pdf/report/?id=5&x=a%20b')
    jq -e '.method == "POST" and .path == "/pdf/report/" and .query == "id=5&x=a%20b" and .host == "shop.example.com"
        and .auth == "Bearer app-token" and .cipi == [] and .cookies == ["s=abc", "t=def"] and .ip == "198.51.100.7" and .body_len == 11' <<< "$R1" >/dev/null \
        && pass "the event: method, path, query, Host, the app's Authorization, cookies, client IP, body" || fail "event via proxy: $R1"
    grep -q '^HTTP/1.1 201' "${TMP}/h1" && [[ "$(grep -ci '^set-cookie:' "${TMP}/h1")" == 2 ]] && grep -qi '^x-app: yes' "${TMP}/h1" \
        && pass "the answer: status, both cookies, the app's headers" || fail "response headers: $(cat "${TMP}/h1")"
    jq -e 'select(.path | contains("/2015-03-31/functions/cipi-shop-web/invocations?Qualifier=live")) | .sig_ok' "${TMP}/lambda.log" >/dev/null \
        && ! jq -e 'select(.sig_ok == false)' "${TMP}/lambda.log" >/dev/null && pass "SigV4 as botocore signs it, on the alias live" || fail "signature: $(cat "${TMP}/lambda.log" | head -c 300)"
    head -c 1048576 /dev/urandom > "${TMP}/up.bin"
    R2=$("${U[@]}" -X PUT --data-binary @"${TMP}/up.bin" -H 'Content-Type: application/octet-stream' 'http://x/pdf/upload/')
    [[ "$(jq -r .body_sha <<< "$R2")" == "$(sha256sum "${TMP}/up.bin" | cut -d' ' -f1)" ]] && pass "1 MB of binary in, byte for byte" || fail "binary request"
    "${U[@]}" -o "${TMP}/bin.out" 'http://x/pdf/binary/'
    python3 -c 'import sys; d = open(sys.argv[1], "rb").read(); sys.exit(0 if d == bytes(range(256)) * 4 else 1)' "${TMP}/bin.out" \
        && pass "binary out (a PDF), byte for byte" || fail "binary response"
    [[ "$("${U[@]}" -o /dev/null -w '%{http_code}' 'http://x/pdf/slow-throttle/')" == 503 ]] && pass "concurrency reached: 503" || fail "throttle"
    [[ "$("${U[@]}" -o /dev/null -w '%{http_code}' 'http://x/pdf/crash/')" == 502 ]] && pass "the function failed: 502" || fail "function error"
    [[ "$(curl -s --unix-socket "${TMP}/proxy.sock" -o /dev/null -w '%{http_code}' -H 'X-Cipi-Lambda: nope' http://x/pdf/)" == 502 ]] && pass "an app without a function: 502" || fail "unknown app"
    head -c 4600000 /dev/zero > "${TMP}/big.bin"
    [[ "$("${U[@]}" -o /dev/null -w '%{http_code}' --data-binary @"${TMP}/big.bin" 'http://x/pdf/upload/')" == 413 ]] && pass "over 4.5 MB: 413" || fail "large body"
    grep -q 'shop POST /pdf/report/ 201' "${TMP}/proxy.log" && ! grep -q 'id=5' "${TMP}/proxy.log" && pass "the log has the path, not the query" || fail "proxy log: $(head -3 "${TMP}/proxy.log")"

    if command -v nginx >/dev/null 2>&1 && [[ -f "${TMP}/ng/nginx.conf" ]]; then
        if nginx -p "${TMP}/ng" -c "${TMP}/ng/nginx.conf" 2>/dev/null; then
            sleep 0.3
            R3=$(curl -s -H 'Host: shop.example.com' -H 'X-Cipi-Lambda: evil' -H 'X-Forwarded-For: 1.2.3.4' -H 'Authorization: Basic dTpw' 'http://127.0.0.1:18087/exports/x/?q=1')
            jq -e '.path == "/exports/x/" and .host == "shop.example.com" and .auth == "Basic dTpw" and .proto == "http" and (.xff | endswith("127.0.0.1"))' <<< "$R3" >/dev/null \
                && pass "through nginx: the route reaches Lambda, the app named by nginx (not the client), Authorization kept" || fail "nginx → proxy: $R3"
            [[ "$(curl -s -H 'Host: shop.example.com' http://127.0.0.1:18087/other/)" == ec2 ]] && pass "through nginx: other paths stay on EC2" || fail "other path"
            nginx -p "${TMP}/ng" -c "${TMP}/ng/nginx.conf" -s stop 2>/dev/null
        else
            echo "  (nginx could not start here: skipped the nginx → proxy checks)"
        fi
    fi
else
    echo "  (curl or botocore missing: skipped the proxy round trips)"
fi

echo "--- nothing changes without Lambda"
jq -n '{plain: {domain: "plain.example.com", proxies: [{prefix: "/api/", upstream: "http://127.0.0.1:9000"}]},
        shop: {domain: "shop.example.com", serverless: {mode: "offload", routes: ["/pdf/"], version: "1"}}}' > "${CIPI_CONFIG}/apps.json"
app_get() { vault_read apps.json | jq -r --arg a "$1" --arg k "$2" '.[$a][$k] // empty'; }
# shellcheck source=/dev/null
source "${LIB}/routes.sh" 2>/dev/null
_routes_check_path shop /pdf/ proxy 2>/dev/null && fail "a proxy on a Lambda route accepted" || pass "a proxy on a Lambda route: refused"
_routes_check_path shop /pdf redirect 2>/dev/null && fail "a redirect of /pdf accepted" || pass "a redirect of the route without its slash: refused"
_routes_check_path shop /api/ proxy 2>/dev/null && pass "another prefix: accepted" || fail "other prefix refused"
_routes_check_path plain /pdf/ proxy 2>/dev/null && pass "an app without Lambda: as before" || fail "plain app routes"
_routes_check_path shop /pdf/ lambda 2>/dev/null && pass "a Lambda route checked against itself: accepted (an update)" || fail "lambda self"
eval "$(sed -n '/^_deploy_serverless() {/,/^}/p' "${LIB}/deploy.sh")"
OUT=$(_deploy_serverless plain; echo "rc=$?")
[[ "$OUT" == "rc=0" ]] && pass "deploy: an app without Lambda gets nothing, status 0" || fail "deploy hook on a plain app: $OUT"
grep -q 'sls_line=$(_deploy_serverless "$app") || sls_rc=$?' "${LIB}/deploy.sh" && grep -q 'rb_sls=$(_deploy_serverless "$app") || rb_sls_rc=$?' "${LIB}/deploy.sh" \
    && pass "deploy and rollback call it" || fail "deploy hooks"
grep -q 'if \[\[ $post_rc -eq 0 && $sls_rc -ne 0 \]\]' "${LIB}/deploy.sh" && pass "a Lambda that did not follow fails the deploy (the EC2 release stays)" || fail "deploy rc"
grep -q 'sudo -n -l /usr/local/bin/cipi serverless deploy "$APP" --auto' "${LIB}/cipi-app-deploy.sh" \
    && grep -q '${LAMBDA_LINE:+' "${LIB}/cipi-app-deploy.sh" && pass "push deploy: only with the app's sudoers rule" || fail "push hook"
grep -q 'del(.reverb, .reverb_port, .reverb_prev_broadcast, .serverless)' "${LIB}/sync.sh" && pass "sync import: Lambda stays with the source server" || fail "sync"
grep -q 'serverless: ((.serverless // null)' "${LIB}/common.sh" && ! grep -q 'env_hash' <<< "$(sed -n '/serverless: ((.serverless/,/end)/p' "${LIB}/common.sh")" \
    && pass "apps-public.json: the settings, no hash of a secret" || fail "public json"

echo "--- command, help, completion, panel"
grep -q 'serverless|lambda) _maybe_cmd_help serverless' "${ROOT}/cipi" && pass "cipi serverless dispatched" || fail "dispatch"
grep -q 'serverless|lambda|bref)' "${ROOT}/cipi" && grep -q 'nginx cache aws serverless smtp' "${ROOT}/cipi" && pass "help topic" || fail "help topic"
grep -q 'setup enable disable deploy status doctor env logs run cutover failback eject uninstall' "${LIB}/completion.sh" && pass "completion" || fail "completion"
SUD="${LIB}/cipi-api-sudoers.sh"
for c in "serverless status *" "serverless doctor *" "serverless enable *" "serverless disable *" "serverless deploy *" "serverless env sync *" "serverless cutover *" "serverless failback *"; do
    grep -qF "/usr/local/bin/cipi ${c}, " "$SUD" && pass "sudoers: cipi ${c}" || fail "sudoers misses cipi ${c}"
done
grep -qF "cipi serverless uninstall" "$SUD" && fail "the panel may uninstall Lambda" || pass "sudoers: no serverless uninstall"
grep -qF "cipi serverless run" "$SUD" && fail "the panel may run artisan on Lambda" || pass "sudoers: no serverless run"
if command -v visudo >/dev/null 2>&1; then
    ( source "$SUD"; sed -n "/<<'SUDOEOF'/,/^SUDOEOF/p" "$SUD" | sed '1d;$d' ) > "${TMP}/sudoers"
    visudo -cf "${TMP}/sudoers" >/dev/null 2>&1 && pass "the panel's whitelist passes visudo" || fail "visudo: $(visudo -cf "${TMP}/sudoers" 2>&1 | head -2)"
fi
grep -q '^serverless_deploy_fail|Serverless|' "${LIB}/notifications.sh" && grep -q 'serverless_deploy_fail"$' "${LIB}/notifications.sh" \
    && pass "notifications: a failed Lambda deploy is urgent" || fail "triggers"
grep -q 'routes timeout concurrency nat assets routes-vps origin since function' "${LIB}/actions-ledger.sh" && pass "ledger shows the serverless flags" || fail "ledger flags"
grep -q '_sls_refuse_panel "Removing Lambda' "${LIB}/serverless.sh" && pass "uninstall refuses www-data" || fail "panel refusal"
grep -q 'Lambda is set up on this server — sudo cipi serverless uninstall first' "${LIB}/aws.sh" && pass "aws uninstall waits for serverless uninstall" || fail "aws uninstall guard"

echo "--- the Python helpers reach the server"
# self-update copies lib/*.sh; a .py lands in /opt/cipi/lib only if something
# installs it: setup, the new self-update, and — for a server updated by an
# older self-update — the 5.31.0 migration, run from the release being installed.
for f in cipi-serverless.py cipi-lambda-proxy.py; do
    python3 -c "import ast, sys; ast.parse(open(sys.argv[1]).read())" "${LIB}/${f}" && pass "${f} parses" || fail "${f} does not parse"
done
grep -q 'for f in cipi-serverless.py cipi-lambda-proxy.py; do' "${ROOT}/setup.sh" && grep -q 'install -o root -g root -m 600 "cipi-install/lib/${f}" "/opt/cipi/lib/${f}"' "${ROOT}/setup.sh" \
    && pass "setup.sh installs the helpers" || fail "setup.sh misses the helpers"
grep -q 'for pyf in cipi-serverless.py cipi-lambda-proxy.py; do' "${LIB}/self-update.sh" && grep -q 'systemctl try-restart cipi-lambda-proxy.service' "${LIB}/self-update.sh" \
    && pass "self-update installs the helpers and refreshes a running proxy" || fail "self-update misses the helpers"
bash -n "${LIB}/migrations/5.31.0.sh" && pass "migration 5.31.0 parses" || fail "migration parse"
M="${TMP}/mig"; mkdir -p "${M}/upd/lib/migrations" "${M}/opt"
cp "${LIB}/cipi-serverless.py" "${LIB}/cipi-lambda-proxy.py" "${M}/upd/lib/"; cp "${LIB}/migrations/5.31.0.sh" "${M}/upd/lib/migrations/"
if CIPI_UPDATE_TMP="${M}/upd" CIPI_LIB="${M}/opt" bash "${M}/upd/lib/migrations/5.31.0.sh" >/dev/null 2>&1 \
    && cmp -s "${M}/opt/cipi-serverless.py" "${LIB}/cipi-serverless.py" && cmp -s "${M}/opt/cipi-lambda-proxy.py" "${LIB}/cipi-lambda-proxy.py"; then
    pass "migration 5.31.0: the helpers from the release being installed"
else
    fail "migration 5.31.0 did not install the helpers"
fi
if [[ "$(id -u)" == 0 ]]; then
    [[ "$(stat -c '%a %U' "${M}/opt/cipi-serverless.py")" == "600 root" ]] && pass "migration 5.31.0: root's, 0600" || fail "helper mode: $(stat -c '%a %U' "${M}/opt/cipi-serverless.py")"
fi
rm -f "${M}/opt/"*.py
CIPI_LIB="${M}/opt" bash "${M}/upd/lib/migrations/5.31.0.sh" >/dev/null 2>&1 && [[ -f "${M}/opt/cipi-lambda-proxy.py" ]] \
    && pass "migration 5.31.0: from its own tree without CIPI_UPDATE_TMP" || fail "migration without CIPI_UPDATE_TMP"
CIPI_LIB="${M}/none" bash "${M}/upd/lib/migrations/5.31.0.sh" >/dev/null 2>&1 && pass "migration 5.31.0 never fails the update" || fail "migration failed"

echo ""
echo "Passed: ${PASS}  Failed: ${FAIL}"
[[ $FAIL -eq 0 ]]
