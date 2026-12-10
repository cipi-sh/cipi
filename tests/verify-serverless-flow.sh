#!/bin/bash
# Cipi — Lambda for a Laravel app, end to end against a stand-in AWS CLI
# (tests/fixtures/fake-aws.py), with a real app user and a release on disk
# whose .env is read by the real vlucas/phpdotenv.
#  - setup: a private /26 in the server's VPC and availability zone, the two
#    security groups (the server's added to the ones it has), NAT through the
#    server (source/destination check off, MASQUERADE in before.rules, the
#    default route to its interface), the bucket, the proxy's invoke-only
#    user and its key (0400, the proxy's user), the proxy's units.
#  - enable offload: the role (boundary, its own parameters and logs), the
#    parameters (secrets, as Laravel reads them, ${VAR} included), the
#    function (layer of Bref for PHP 8.4, the private address for the
#    database and Valkey, no AWS key), checked on $LATEST before version 1
#    goes live on the alias; the ports forwarded, the sudoers rule.
#  - deploy: the same release twice publishes nothing; a new release a new
#    version; a rollback on EC2 moves the alias back without building; a new
#    release that answers 500 is not published and the alias stays.
#  - env sync: only the changed secret written; low concurrency quota warned.
#  - run, status, doctor, eject, cipi.yml plan.
#  - disable: functions, role, parameters, routes, sudoers, ports gone.
#  - primary: API Gateway on the alias, the certificate (with the aliases),
#    the edge function, no distribution until the certificate is issued, then
#    CloudFront and the bucket policy; cutover refused before CloudFront is
#    deployed and checked, then live; disable refused while live; failback,
#    disable: CloudFront disabled then deleted, certificate and API deleted.
#  - NAT gateway and back; uninstall refused while an app uses Lambda,
#    partial while Lambda still holds network interfaces, then complete.
# Needs root, useradd, sudo, jq, perl, python3, php, openssl, git (for
# phpdotenv; a small stand-in without network) — a throwaway container.
# Run from repo root: bash tests/verify-serverless-flow.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(id -u)" -ne 0 ]] || ! command -v useradd >/dev/null 2>&1 || ! command -v sudo >/dev/null 2>&1; then
    echo "  (skipped: needs root, useradd and sudo — run it in a throwaway container)"; exit 0
fi
for c in jq perl python3 php openssl; do command -v "$c" >/dev/null 2>&1 || { echo "  ($c not installed)"; exit 1; }; done
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && chmod 755 . && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
APP=slsshop
MADE_LAMBDA_USER=false
cleanup() {
    id "$APP" &>/dev/null && userdel -r "$APP" &>/dev/null
    [[ "$MADE_LAMBDA_USER" == true ]] && id cipi-lambda &>/dev/null && userdel cipi-lambda &>/dev/null
    rm -rf "${TMP:?}"
}
trap cleanup EXIT
id "$APP" &>/dev/null && { echo "  (user $APP exists already: not touching it)"; exit 1; }
id cipi-lambda &>/dev/null || MADE_LAMBDA_USER=true
useradd -m -d "/home/${APP}" -s /bin/bash "$APP" || exit 1

export FAKE_AWS_STATE="${TMP}/aws"; mkdir -p "$FAKE_AWS_STATE" "${TMP}/bin"
cp "${ROOT}/tests/fixtures/fake-aws.py" "${TMP}/bin/aws"; chmod 755 "${TMP}/bin/aws"
# What changes the machine, recorded instead of done.
for c in systemctl ufw sysctl; do
    cat > "${TMP}/bin/${c}" <<EOF
#!/bin/bash
echo "${c} \$*" >> "${TMP}/system.log"
if [[ "${c}" == systemctl ]]; then
    case "\$1" in
        is-active) [[ -f "${TMP}/active-\${@: -1}" ]]; exit ;;
        restart) touch "${TMP}/active-\$2" ;;
        enable) [[ "\$2" == --now ]] && for u in "\${@:3}"; do touch "${TMP}/active-\$u"; done ;;
        disable) for u in "\${@:2}"; do [[ "\$u" == --now ]] || rm -f "${TMP}/active-\$u"; done ;;
    esac
fi
exit 0
EOF
    chmod 755 "${TMP}/bin/${c}"
done
printf '#!/bin/bash\nexit 0\n' > "${TMP}/bin/ss"; chmod 755 "${TMP}/bin/ss"
printf '#!/bin/bash\nsleep 1\n' > "${TMP}/socket-proxyd"; chmod 755 "${TMP}/socket-proxyd"
cat > "${TMP}/bin/curl" <<EOF
#!/bin/bash
echo "curl \$*" >> "${TMP}/system.log"
for a in "\$@"; do [[ "\$a" == https://*.cloudfront.net/* ]] && { cat "${TMP}/cf-code" 2>/dev/null || echo 000; exit 0; }; done
exec /usr/bin/curl "\$@"
EOF
chmod 755 "${TMP}/bin/curl"
export PATH="${TMP}/bin:${PATH}"

CIPI_LIB="${ROOT}/lib"; CIPI_CONFIG="${TMP}/etc"; CIPI_LOG="${TMP}/log"
mkdir -p "$CIPI_CONFIG" "$CIPI_LOG"; chmod 700 "$CIPI_CONFIG"
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
SLS_ETC="${TMP}/cipi-lambda-etc"; SLS_VAR="${TMP}/cipi-lambda-var"; SLS_BIN="${TMP}/cipi-lambda-bin"
SLS_UNITS="${TMP}/units"; SLS_SUDOERS="${TMP}/sudoers.d"; SLS_SYSCTL="${TMP}/60-cipi-lambda-nat.conf"
SLS_SOCKET_PROXYD="${TMP}/socket-proxyd"; SLS_PHP_BIN=/usr/bin/php
AWS_UFW_BEFORE="${TMP}/before.rules"
mkdir -p "$SLS_UNITS" "$SLS_SUDOERS"
printf '# ufw before.rules\n*filter\n:ufw-before-input - [0:0]\nCOMMIT\n' > "$AWS_UFW_BEFORE"; cp "$AWS_UFW_BEFORE" "${TMP}/before.orig"
# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh" || { echo "common.sh does not load"; exit 1; }
openssl rand -hex 32 > "${CIPI_CONFIG}/.vault_key"; chmod 600 "${CIPI_CONFIG}/.vault_key"
# shellcheck source=/dev/null
source "${CIPI_LIB}/serverless.sh"
hostname() { echo testhost; }
cipi_notify() { printf '%s | %s\n' "$3" "$1" >> "${TMP}/notify.log"; }
_aws_guard_effective() { return 0; }
_aws_imds() { case "$1" in meta-data/public-ipv4) echo 203.0.113.10 ;; meta-data/instance-id) echo i-0abc ;; *) return 1 ;; esac; }
# nginx itself is tested by verify-serverless.sh: here, what would be regenerated.
_sls_vhost_apply() { { echo "vhost $1"; serverless_nginx_blocks "$1" ""; } >> "${TMP}/vhost.log"; }

fake() { jq -c "$1" "${FAKE_AWS_STATE}/state.json"; }
calls() { grep -c "$1" "${FAKE_AWS_STATE}/calls.log" 2>/dev/null || echo 0; }
st() { vault_read apps.json | jq -r --arg a "$APP" ".[\$a].serverless${1}"; }
cfgv() { vault_read serverless.json | jq -r "$1"; }
run() { ( "$@" ) > "${TMP}/out" 2>&1; }

# ── The app: a release of a Laravel app with Bref, as a deploy leaves it ──
H="/home/${APP}"
DOTENV="${TMP}/dotenv"; mkdir -p "$DOTENV"
if ( cd "$DOTENV" && for r in vlucas/phpdotenv GrahamCampbell/Result-Type schmittjoh/php-option; do
        timeout 60 git clone -q --depth 1 "https://github.com/${r}" "$(basename "$r")" || exit 1; done ) 2>/dev/null; then
    REAL_DOTENV=true
else
    REAL_DOTENV=false
fi
mkrelease() {   # <n>
    local r="${H}/releases/$1"
    mkdir -p "$r"/{vendor/bref/bref,public/build,bootstrap/cache,app}
    if [[ "$REAL_DOTENV" == true ]]; then
        cp -r "$DOTENV" "$r/vendor/dotenv"
        cat > "$r/vendor/autoload.php" <<'PHP'
<?php
spl_autoload_register(function ($c) {
    $map = ['Dotenv\\' => __DIR__ . '/dotenv/phpdotenv/src/', 'GrahamCampbell\\ResultType\\' => __DIR__ . '/dotenv/Result-Type/src/', 'PhpOption\\' => __DIR__ . '/dotenv/php-option/src/PhpOption/'];
    foreach ($map as $p => $d) { if (strncmp($c, $p, strlen($p)) === 0) { $f = $d . str_replace('\\', '/', substr($c, strlen($p))) . '.php'; if (is_file($f)) require $f; return; } }
});
PHP
    else
        # Without network: a stand-in that reads KEY=VALUE and ${VAR}.
        mkdir -p "$r/vendor/fake"
        cat > "$r/vendor/autoload.php" <<'PHP'
<?php
namespace Dotenv;
final class Dotenv {
    private $dir;
    public static function createArrayBacked($dir) { $d = new self; $d->dir = $dir; return $d; }
    public function load() {
        $out = [];
        foreach (file($this->dir . '/.env', FILE_IGNORE_NEW_LINES) as $l) {
            if ($l === '' || $l[0] === '#' || strpos($l, '=') === false) continue;
            [$k, $v] = explode('=', $l, 2); $v = trim($v, '"');
            $out[$k] = preg_replace_callback('/\$\{(\w+)\}/', fn($m) => $out[$m[1]] ?? '', $v);
        }
        return $out;
    }
}
PHP
    fi
    cat > "$r/composer.lock" <<'J'
{"packages": [
 {"name": "laravel/framework", "version": "v12.4.0", "require": {"php": "^8.2"}},
 {"name": "bref/bref", "version": "3.0.4"}, {"name": "bref/laravel-bridge", "version": "3.0.1"},
 {"name": "bref/secrets-loader", "version": "1.2.0"},
 {"name": "filament/support", "version": "v3.3.0", "require": {"ext-intl": "*"}}]}
J
    echo '{"require": {"php": "^8.2"}}' > "$r/composer.json"
    jq -n '{"php-84": {"eu-south-1": 26}, "arm-php-84": {"eu-south-1": 26}}' > "$r/vendor/bref/bref/layers.json"
    echo '<?php // front controller' > "$r/public/index.php"
    echo "console.log($1)" > "$r/public/build/app-$1.js"; echo ico > "$r/public/favicon.ico"
    printf '#!/usr/bin/env php\n<?php\n' > "$r/artisan"; chmod 755 "$r/artisan"
    ln -sfn ../../shared/.env "$r/.env"
    mkdir -p "$r/.git" "$r/node_modules/x"; echo x > "$r/node_modules/x/i.js"
    chown -R "${APP}:${APP}" "$r"
}
mkdir -p "${H}/shared"
cat > "${H}/shared/.env" <<'EOF'
APP_NAME="Slow Shop"
APP_ENV=production
APP_KEY=base64:c2VjcmV0LWFwcC1rZXk=
APP_URL=https://shop.example.com
DB_CONNECTION=mysql
DB_HOST=127.0.0.1
DB_PORT=3306
DB_DATABASE=slsshop
DB_USERNAME=slsshop
DB_PASSWORD="p@ss word#1"
REDIS_HOST=127.0.0.1
REDIS_PORT=6401
REDIS_PASSWORD=valkeypass
SESSION_DRIVER=redis
CACHE_STORE=redis
QUEUE_CONNECTION=redis
MAIL_MAILER=smtp
MAIL_HOST=127.0.0.1
MAIL_PORT=25
MAIL_FROM_NAME="${APP_NAME}"
AWS_ACCESS_KEY_ID=AKIAAPPOWNKEY000000
AWS_SECRET_ACCESS_KEY=appownsecret
AWS_DEFAULT_REGION=eu-south-1
EOF
chown -R "${APP}:${APP}" "$H"; chmod 640 "${H}/shared/.env"
mkrelease 7
ln -sfn releases/7 "${H}/current"

jq -n --arg a "$APP" '{($a): {domain: "shop.example.com", aliases: ["www.shop.example.com"], php: "8.4", user: $a,
    health_url: "https://shop.example.com/up", health_expect: "200", valkey_port: 6401}}' | vault_write apps.json
jq -n '{account: "123456789012", region: "eu-south-1", instance: "i-0abc", role: "cipi-server"}' | vault_write aws.json
# The account owner has put the current boundary in place.
python3 - "${FAKE_AWS_STATE}/state.json" "$(_aws_policy_boundary)" <<'PY'
import json, sys
s = {"users": {}, "identities": {}, "buckets": {}, "boundary_doc": json.loads(sys.argv[2])}
json.dump(s, open(sys.argv[1], "w"))
PY

echo "=== Lambda flow (real phpdotenv: ${REAL_DOTENV}) ==="
echo "--- refused before anything is created"
cp "${FAKE_AWS_STATE}/state.json" "${TMP}/state.bak"
python3 - "${FAKE_AWS_STATE}/state.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1])); s["boundary_doc"] = {"Statement": [{"Sid": "SendMail"}]}; json.dump(s, open(sys.argv[1], "w"))
PY
run _sls_enable "$APP" --mode=offload --routes=/pdf/ && fail "enabled with the old boundary" || {
    grep -q 'has no statements for Lambda yet (LambdaLogs' "${TMP}/out" && pass "an old boundary: refused, the Sids missing named" || fail "old boundary: $(cat "${TMP}/out")"; }
[[ "$(fake '.subnets | length')" == 0 && "$(fake '.functions | length')" == 0 ]] && pass "nothing created" || fail "created with the old boundary"
cp "${TMP}/state.bak" "${FAKE_AWS_STATE}/state.json"
run _sls_enable "$APP" --mode=offload && fail "offload without routes" || { grep -q 'offload needs the routes' "${TMP}/out" && pass "offload without routes: refused" || fail "no routes: $(cat "${TMP}/out")"; }
run _sls_enable "$APP" --mode=primary --timeout=60 && fail "primary 60 s" || { grep -q 'at most 28 seconds' "${TMP}/out" && pass "primary: 60 s refused" || fail "timeout: $(cat "${TMP}/out")"; }
run _sls_enable "$APP" --mode=offload --routes=/ && fail "route /" || pass "route / refused"
jq '.packages |= map(select(.name != "bref/secrets-loader"))' "${H}/releases/7/composer.lock" > "${TMP}/l" && cp "${TMP}/l" "${H}/releases/7/composer.lock"
run _sls_enable "$APP" --mode=offload --routes=/pdf/ && fail "enabled without bref/secrets-loader" || {
    grep -q 'composer require bref/secrets-loader' "${TMP}/out" && pass "a package missing: refused, with the command" || fail "missing package: $(cat "${TMP}/out")"; }
mkrelease 7

echo "--- setup and enable (offload)"
run _sls_enable "$APP" --mode=offload --routes=/pdf/,/exports/ --memory=2048 --timeout=60 --concurrency=20 && pass "enable offload" || fail "enable: $(cat "${TMP}/out")"
SUB=$(cfgv .subnet)
[[ "$(fake ".subnets[\"${SUB}\"].cidr")" == '"172.31.255.192/26"' && "$(fake ".subnets[\"${SUB}\"].az")" == '"eu-south-1a"' ]] \
    && pass "subnet: the last free /26, in the server's zone" || fail "subnet: $(fake '.subnets')"
SGL=$(cfgv .sg_lambda); SGI=$(cfgv .sg_instance)
[[ "$(fake '.instance.sgs')" == "$(jq -nc --arg g "$SGI" '["sg-base", $g]')" ]] && pass "the server keeps its groups, gets the functions' one" || fail "instance groups: $(fake '.instance.sgs')"
fake ".sgs[\"${SGI}\"].ingress[0][0].UserIdGroupPairs[0].GroupId" | grep -q "$SGL" && pass "the server's group lets the functions in" || fail "ingress"
[[ "$(fake '.instance.srcdst')" == false ]] && grep -q 'MASQUERADE' "$AWS_UFW_BEFORE" && grep -q -- '-s 172.31.255.192/26 -d 172.31.0.0/16 -j RETURN' "$AWS_UFW_BEFORE" \
    && grep -q 'net.ipv4.ip_forward=1' "$SLS_SYSCTL" && grep -q 'ufw route allow from 172.31.255.192/26' "${TMP}/system.log" \
    && pass "NAT: through the server (not the VPC's own traffic)" || fail "nat: $(cat "$AWS_UFW_BEFORE")"
[[ "$(fake ".rtbs[\"$(cfgv .route_table)\"].routes[\"0.0.0.0/0\"]")" == '"eni-main"' ]] && pass "default route to the server's interface" || fail "route: $(fake '.rtbs')"
BK=$(cfgv .bucket)
[[ "$BK" =~ ^cipi-lambda-[0-9a-f]{12}$ ]] && fake ".buckets[\"${BK}\"].config[\"put-bucket-lifecycle-configuration\"]" | grep -q 'artifacts/' \
    && fake ".buckets[\"${BK}\"].config[\"put-public-access-block\"]" | grep -q 'BlockPublicPolicy=true' \
    && pass "bucket: private, old code expires" || fail "bucket: $(fake '.buckets')"
IU=$(cfgv .invoke_user)
[[ "$IU" == cipi-lambda-i-0abc ]] && fake ".users[\"${IU}\"].policies[\"cipi-invoke\"].Statement[0].Action == [\"lambda:InvokeFunction\"]" | grep -q true \
    && fake ".users[\"${IU}\"].boundary" | grep -q 'policy/cipi-app-boundary' && pass "the proxy's user: invoke only, with the boundary" || fail "invoke user: $(fake ".users")"
[[ "$(stat -c '%U %a' "${SLS_ETC}/credentials")" == "cipi-lambda 400" ]] && jq -e '.access_key_id | startswith("AKIA")' "${SLS_ETC}/credentials" >/dev/null \
    && pass "its key: 0400, the proxy's user's" || fail "credentials: $(stat -c '%U %a' "${SLS_ETC}/credentials")"
grep -q "SocketGroup=www-data" "${SLS_UNITS}/cipi-lambda-proxy.socket" && grep -q 'SocketMode=0660' "${SLS_UNITS}/cipi-lambda-proxy.socket" \
    && grep -q '^User=cipi-lambda$' "${SLS_UNITS}/cipi-lambda-proxy.service" && grep -q 'ProtectHome=yes' "${SLS_UNITS}/cipi-lambda-proxy.service" \
    && cmp -s "${SLS_BIN}/proxy.py" "${CIPI_LIB}/cipi-lambda-proxy.py" && pass "proxy: socket for root and www-data, its own user, its code" || fail "proxy units"

FN=cipi-${APP}-web
ROLE=cipi-${APP}-lambda
fake ".roles[\"${ROLE}\"].boundary" | grep -q 'policy/cipi-app-boundary' && fake ".roles[\"${ROLE}\"].trust.Statement[0].Principal.Service" | grep -q lambda.amazonaws.com \
    && pass "role: with the boundary, for Lambda" || fail "role: $(fake ".roles")"
fake ".roles[\"${ROLE}\"].policies[\"cipi-lambda\"].Statement[] | select(.Sid == \"Secrets\") | .Resource" | grep -q ":parameter/cipi/${APP}/\*" \
    && fake ".roles[\"${ROLE}\"].policies[\"cipi-lambda\"].Statement[] | select(.Sid == \"Logs\") | .Resource[0]" | grep -q "log-group:/aws/lambda/cipi-${APP}-" \
    && pass "role policy: its own parameters and logs" || fail "role policy"
[[ "$(fake ".params[\"/cipi/${APP}/APP_KEY\"]")" == '"base64:c2VjcmV0LWFwcC1rZXk="' && "$(fake ".params[\"/cipi/${APP}/DB_PASSWORD\"]")" == '"p@ss word#1"' ]] \
    && pass "SSM: the secrets as Laravel reads them (quotes)" || fail "params: $(fake '.params')"
if [[ "$REAL_DOTENV" == true ]]; then
    [[ "$(fake ".functions[\"${FN}\"].env.MAIL_FROM_NAME")" == '"Slow Shop"' ]] && pass "phpdotenv: \${APP_NAME} interpolated" || fail "interpolation: $(fake ".functions[\"${FN}\"].env.MAIL_FROM_NAME")"
fi
E=$(fake ".functions[\"${FN}\"].env")
jq -e --arg a "$APP" '.APP_KEY == ("bref-ssm:/cipi/" + $a + "/APP_KEY") and .DB_HOST == "172.31.5.10" and .REDIS_HOST == "172.31.5.10" and .MAIL_HOST == "172.31.5.10"
    and .LOG_CHANNEL == "stderr" and .BREF_RUNTIME == "Bref\\FpmRuntime\\Main" and .BREF_BINARY_RESPONSES == "1" and .CIPI_RELEASE == "7"
    and (has("AWS_ACCESS_KEY_ID") or has("AWS_SECRET_ACCESS_KEY") or has("AWS_DEFAULT_REGION") | not)' <<< "$E" >/dev/null \
    && pass "function env: references, the private address, no AWS key" || fail "env: $E"
F=$(fake ".functions[\"${FN}\"]")
jq -e '.layer == "arn:aws:lambda:eu-south-1:873528684822:layer:php-84:26" and .runtime == "provided.al2023" and .handler == "public/index.php"
    and .memory == 2048 and .timeout == 60 and .arch == "x86_64" and .alias == "1" and .concurrency == 20
    and .vpc.SubnetIds == [$s] and .vpc.SecurityGroupIds == [$g] and .tags["cipi:server"] == "i-0abc"' --arg s "$SUB" --arg g "$SGL" <<< "$F" >/dev/null \
    && pass "function: Bref's layer, memory, timeout, the subnet, version 1 on the alias, concurrency" || fail "function: $(jq -c 'del(.env)' <<< "$F")"
[[ "$(jq -r 'select(.qualifier == "$LATEST") | .payload | fromjson | .rawPath + " " + .headers.host' "${FAKE_AWS_STATE}/invokes.log" | head -1)" == "/up shop.example.com" ]] \
    && pass "checked on \$LATEST (the app's /up on its host) before going live" || fail "health: $(head -2 "${FAKE_AWS_STATE}/invokes.log")"
[[ "$(fake ".groups[\"/aws/lambda/${FN}\"].retention")" == 14 ]] && pass "logs kept 14 days" || fail "logs"
fake ".buckets[\"${BK}\"].keys[0]" | grep -q "artifacts/${APP}/7-" && pass "the package uploaded under artifacts/" || fail "upload"
[[ "$(st '.ports | join(",")')" == "25,3306,6401" ]] && [[ -f "${SLS_UNITS}/cipi-lambda-fwd-3306.socket" && -f "${SLS_UNITS}/cipi-lambda-fwd-6401.socket" ]] \
    && grep -q 'ListenStream=172.31.5.10:3306' "${SLS_UNITS}/cipi-lambda-fwd-3306.socket" && grep -q '127.0.0.1:3306' "${SLS_UNITS}/cipi-lambda-fwd-3306.service" \
    && grep -q 'ufw allow proto tcp from 172.31.255.192/26 to 172.31.5.10 port 6401' "${TMP}/system.log" \
    && pass "database, Valkey, mail: on the private address, for the functions' subnet only" || fail "ports: $(st .ports)"
[[ "$(cat "${SLS_SUDOERS}/cipi-${APP}-serverless")" == "${APP} ALL=(root) NOPASSWD: /usr/local/bin/cipi serverless deploy ${APP} --auto" ]] \
    && pass "sudoers: the push deploy's one rule" || fail "sudoers: $(cat "${SLS_SUDOERS}/cipi-${APP}-serverless")"
jq -e --arg a "$APP" '.apps[$a] == {function: ("cipi-" + $a + "-web"), qualifier: "live", timeout: 60}' "${SLS_ETC}/functions.json" >/dev/null \
    && pass "the proxy knows the function" || fail "functions.json: $(cat "${SLS_ETC}/functions.json")"
grep -q 'location ^~ /exports/' "${TMP}/vhost.log" && grep -q 'location ^~ /pdf/' "${TMP}/vhost.log" && pass "nginx: both routes, once the version is live" || fail "vhost: $(cat "${TMP}/vhost.log")"
grep -q 'serverless_change | Cipi Lambda on' "${TMP}/notify.log" && pass "notified" || fail "notify"

echo "--- deploys and rollbacks"
P0=$(calls '"s3", "cp"')
run _sls_deploy "$APP" && grep -q 'already live (version 1)' "${TMP}/out" && [[ "$(calls '"s3", "cp"')" == "$P0" ]] \
    && pass "the same release again: nothing built, nothing published" || fail "redeploy: $(cat "${TMP}/out")"
mkrelease 8; ln -sfn releases/8 "${H}/current"
run serverless_after_deploy "$APP" && [[ "$(fake ".functions[\"${FN}\"].alias")" == '"2"' ]] && [[ "$(st '.versions["8"]')" == 2 ]] \
    && pass "release 8: version 2 live" || fail "deploy 8: $(cat "${TMP}/out")"
ln -sfn releases/7 "${H}/current"; P1=$(calls '"s3", "cp"')
run serverless_after_deploy "$APP" && [[ "$(fake ".functions[\"${FN}\"].alias")" == '"1"' ]] && [[ "$(calls '"s3", "cp"')" == "$P1" ]] && [[ "$(st .release)" == 7 ]] \
    && pass "rollback to 7: the alias back to version 1, nothing built" || fail "rollback: $(cat "${TMP}/out")"
mkrelease 9; ln -sfn releases/9 "${H}/current"; echo 500 > "${FAKE_AWS_STATE}/lambda-mode"
run serverless_after_deploy "$APP" && fail "an unhealthy release went live" || {
    [[ "$(fake ".functions[\"${FN}\"].alias")" == '"1"' && "$(fake ".functions[\"${FN}\"].versions | keys | length")" == 2 ]] \
        && grep -q 'FAILED — still version 1' "${TMP}/out" && pass "release 9 answers 500: not published, the alias stays" || fail "unhealthy: $(cat "${TMP}/out")"; }
grep -q 'serverless_deploy_fail | Cipi Lambda deploy FAILED' "${TMP}/notify.log" && pass "the failure notified (urgent)" || fail "fail notify"
rm -f "${FAKE_AWS_STATE}/lambda-mode"; ln -sfn releases/8 "${H}/current"
run _sls_deploy "$APP" --auto && grep -q 'cipi-serverless-result: ok' "${TMP}/out" && [[ "$(fake ".functions[\"${FN}\"].alias")" == '"2"' ]] \
    && pass "push deploy (--auto): result line for the deploy log" || fail "auto: $(cat "${TMP}/out")"

echo "--- env sync"
P2=$(calls 'put-parameter')
sed -i 's/^REDIS_PASSWORD=.*/REDIS_PASSWORD=newvalkey/' "${H}/shared/.env"
run _sls_env_cmd sync "$APP" && [[ "$(( $(calls 'put-parameter') - P2 ))" == 1 ]] && [[ "$(fake ".params[\"/cipi/${APP}/REDIS_PASSWORD\"]")" == '"newvalkey"' ]] \
    && [[ "$(fake ".functions[\"${FN}\"].alias")" == '"3"' ]] && pass "one secret changed: one parameter written, a new version live" || fail "env sync: $(cat "${TMP}/out")"
python3 - "${FAKE_AWS_STATE}/state.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1])); s["low_quota"] = True; json.dump(s, open(sys.argv[1], "w"))
PY
run _sls_deploy "$APP" --force && [[ "$(st .concurrency_reserved)" == false ]] && pass "low account quota: deployed without a cap, said so" || fail "quota: $(cat "${TMP}/out")"
python3 - "${FAKE_AWS_STATE}/state.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1])); s["low_quota"] = False; json.dump(s, open(sys.argv[1], "w"))
PY

echo "--- run, status, doctor, eject, cipi.yml"
run _sls_run_cmd "$APP" -- migrate:status --pending && grep -q "artisan migrate:status --pending" "${TMP}/out" \
    && fake ".functions[\"cipi-${APP}-artisan\"].env.BREF_RUNTIME" | grep -q ConsoleRuntime && pass "run: artisan on the console function" || fail "run: $(cat "${TMP}/out")"
run _sls_status "$APP" --json && jq -e '.enabled and .mode == "offload" and .alias_version == "4" and .in_sync and .routes == ["/exports/", "/pdf/"] and (tostring | test("p@ss|newvalkey|env_hash") | not)' "${TMP}/out" >/dev/null \
    && pass "status <app> --json: no secret, no hash" || fail "status: $(cat "${TMP}/out")"
run _sls_status --json && jq -e '.setup and .nat == "instance" and .apps[0].app == "slsshop" and .ports == [25, 3306, 6401]' "${TMP}/out" >/dev/null && pass "status --json: the server" || fail "server status: $(cat "${TMP}/out")"
run _sls_doctor "$APP" --json && jq -e '.ok and ([.checks[] | select(.status == "ok") | .item] | any(test("bref/bref 3")))' "${TMP}/out" >/dev/null \
    && pass "doctor --json: nothing in the way" || fail "doctor: $(cat "${TMP}/out")"
sed -i 's/^SESSION_DRIVER=.*/SESSION_DRIVER=file/' "${H}/shared/.env"
run _sls_doctor "$APP" --json --mode=primary && jq -e '(.ok | not) and ([.checks[] | select(.status == "fail") | .item] | index("SESSION_DRIVER=file"))
    and ([.checks[] | select(.status == "warn") | .item] | index(".env changed since the last sync"))' "${TMP}/out" >/dev/null \
    && pass "doctor: file sessions fail primary; a changed .env noticed" || fail "doctor primary: $(cat "${TMP}/out")"
sed -i 's/^SESSION_DRIVER=.*/SESSION_DRIVER=redis/' "${H}/shared/.env"
# Laravel 10 or later — a major that comes after today's included.
LOCK="$(readlink -f "${H}/current")/composer.lock"; cp "$LOCK" "${TMP}/lock.keep"
fwchk() { jq --arg v "$1" '.packages |= map(if .name == "laravel/framework" then .version = $v else . end)' "${TMP}/lock.keep" > "$LOCK"
          _sls_doctor "$APP" --json 2>/dev/null | jq -r --arg v "$1" '.checks[] | select(.item == "laravel/framework " + $v) | .status'; }
[[ "$(fwchk v9.52.16)" == fail && "$(fwchk v14.0.0)" == ok && "$(fwchk v10.48.0)" == ok ]] && pass "doctor: Laravel 10 or later, a future major too" || fail "laravel versions: $(fwchk v9.52.16) $(fwchk v14.0.0)"
cp "${TMP}/lock.keep" "$LOCK"
run _sls_eject "$APP" && grep -q '^service: cipi-slsshop$' "${TMP}/out" && grep -q 'bref-ssm:/cipi/slsshop/APP_KEY' "${TMP}/out" && ! grep -q 'c2VjcmV0' "${TMP}/out" \
    && pass "eject: references, no secret" || fail "eject: $(head -20 "${TMP}/out")"
_YML_ACTIONS=(); _YML_BLOCKERS=()
_sls_yml_plan "$APP" '{"mode":"offload","web":{"memory":2048,"timeout":60,"concurrency":20},"offload":{"routes":["/pdf/","/exports/"]}}'
(( ${#_YML_ACTIONS[@]} == 0 )) && pass "cipi.yml with the same settings: nothing to do" || fail "yml plan: ${_YML_ACTIONS[*]}"

echo "--- disable"
run _sls_disable "$APP" && pass "disable" || fail "disable: $(cat "${TMP}/out")"
[[ "$(fake '.functions | length')" == 0 && "$(fake '.roles | length')" == 0 ]] && [[ "$(fake ".params | keys | map(select(startswith(\"/cipi/${APP}/\"))) | length")" == 0 ]] \
    && pass "functions, role and parameters deleted" || fail "left: $(fake '{f: (.functions | keys), r: (.roles | keys), p: (.params | keys)}')"
[[ "$(st '// "gone"')" == gone && ! -f "${SLS_SUDOERS}/cipi-${APP}-serverless" && ! -f "${SLS_UNITS}/cipi-lambda-fwd-3306.socket" ]] \
    && [[ "$(jq '.apps | length' "${SLS_ETC}/functions.json")" == 0 ]] && pass "state, sudoers, forwarded ports, proxy entry removed" || fail "disable leftovers"
tail -3 "${TMP}/vhost.log" | grep -q 'location' && fail "routes still in nginx" || pass "the routes left nginx first"

echo "--- primary"
run _sls_enable "$APP" --mode=primary && pass "enable primary" || fail "primary: $(cat "${TMP}/out")"
API=$(st .primary.api_id)
fake ".apis[\"${API}\"].integrations[]" | jq -e '.uri == "arn:aws:lambda:eu-south-1:123456789012:function:cipi-slsshop-web:live" and .format == "2.0"' >/dev/null \
    && fake ".apis[\"${API}\"]" | jq -e '.routes[0].key == "$default" and .stages == ["$default"]' >/dev/null \
    && pass "API Gateway: \$default route and stage, to the alias, format 2.0" || fail "api: $(fake '.apis')"
fake ".functions[\"${FN}\"].permissions[0]" | jq -e '.principal == "apigateway.amazonaws.com" and .qualifier == "live" and (.source | endswith(":'"${API}"'/*"))' >/dev/null \
    && pass "API Gateway may invoke the alias, from this API only" || fail "permission: $(fake ".functions[\"${FN}\"].permissions")"
CERT=$(st .primary.cert_arn)
fake ".certs[\"${CERT}\"]" | jq -e '.domain == "shop.example.com" and .sans == ["www.shop.example.com"]' >/dev/null && [[ "$(st .primary.cert_status)" == PENDING_VALIDATION ]] \
    && grep -q '_x.shop.example.com.' "${TMP}/out" && pass "certificate requested for the domain and its alias; DNS records printed" || fail "cert: $(cat "${TMP}/out")"
fake '.cf_functions["cipi-slsshop-host"]' | jq -e '.stage == "LIVE" and (.code | contains("x-forwarded-host"))' >/dev/null && pass "edge function: X-Forwarded-Host, published" || fail "cf function"
[[ "$(fake '.dists | length')" == 0 ]] && pass "no distribution before the certificate is issued" || fail "distribution too early"
run _sls_cutover "$APP" && fail "cutover without CloudFront" || { grep -q 'not issued yet' "${TMP}/out" && pass "cutover: refused before the certificate" || fail "cutover early: $(cat "${TMP}/out")"; }
python3 - "${FAKE_AWS_STATE}/state.json" "$CERT" <<'PY'
import json, sys
s = json.load(open(sys.argv[1])); s["certs"][sys.argv[2]]["status"] = "ISSUED"; json.dump(s, open(sys.argv[1], "w"))
PY
run _sls_enable "$APP" && pass "enable again once issued" || fail "enable 2: $(cat "${TMP}/out")"
DIST=$(st .primary.distribution_id)
DC=$(fake ".dists[\"${DIST}\"].config")
jq -e '.Aliases.Items == ["shop.example.com", "www.shop.example.com"] and (.Origins.Items[] | select(.Id == "lambda") | .DomainName | endswith(".execute-api.eu-south-1.amazonaws.com"))
    and (.Origins.Items[] | select(.Id == "ec2") | .DomainName == "ec2-203-0-113-10.eu-south-1.compute.amazonaws.com")
    and ([.CacheBehaviors.Items[].PathPattern] | index("/build/*") and index("/favicon.ico") and index("/.well-known/acme-challenge/*"))' <<< "$DC" >/dev/null \
    && pass "CloudFront: API Gateway, EC2 (public DNS), assets found in public/" || fail "distribution: $(jq -c '{a: .Aliases, b: [.CacheBehaviors.Items[].PathPattern]}' <<< "$DC")"
fake ".buckets[\"${BK}\"].config[\"put-bucket-policy\"]" | grep -q "assets/${APP}/\*" && fake ".buckets[\"${BK}\"].config[\"put-bucket-policy\"]" | grep -q "distribution/${DIST}" \
    && pass "bucket policy: the assets for this distribution only" || fail "bucket policy: $(fake ".buckets[\"${BK}\"].config[\"put-bucket-policy\"]")"
grep -q "s3 sync .*public/build s3://${BK}/assets/${APP}/build" <(sed 's/"//g; s/,//g' "${FAKE_AWS_STATE}/calls.log") && pass "assets copied to S3" || fail "assets sync"
run _sls_deploy "$APP" --force && fake ".dists[\"${DIST}\"].invalidations[-1]" | grep -q '/\*' && pass "a deploy invalidates CloudFront" || fail "invalidation: $(cat "${TMP}/out")"
run _sls_cutover "$APP" && fail "cutover while CloudFront deploys" || { grep -q 'still deploying' "${TMP}/out" && pass "cutover: refused while CloudFront deploys" || fail "cutover inprogress: $(cat "${TMP}/out")"; }
python3 - "${FAKE_AWS_STATE}/state.json" "$DIST" <<'PY'
import json, sys
s = json.load(open(sys.argv[1])); s["dists"][sys.argv[2]]["status"] = "Deployed"; json.dump(s, open(sys.argv[1], "w"))
PY
echo 503 > "${TMP}/cf-code"
run _sls_cutover "$APP" && fail "cutover with CloudFront answering 503" || { grep -q 'answered 503, expected 200' "${TMP}/out" && pass "cutover: refused when CloudFront does not answer" || fail "cutover 503: $(cat "${TMP}/out")"; }
echo 200 > "${TMP}/cf-code"
run _sls_cutover "$APP" && grep -q "CNAME  shop.example.com  →  d" "${TMP}/out" && [[ "$(st .primary.live)" == true ]] \
    && pass "cutover: the CNAME records, live" || fail "cutover: $(cat "${TMP}/out")"
run _sls_disable "$APP" && fail "disabled while cut over" || { grep -q 'failback' "${TMP}/out" && pass "disable refused while cut over" || fail "disable live: $(cat "${TMP}/out")"; }
run _sls_enable "$APP" --mode=offload --routes=/pdf/ && fail "offload while cut over" || pass "mode change refused while cut over"
run _sls_failback "$APP" && grep -q "A     shop.example.com  →  203.0.113.10" "${TMP}/out" && [[ "$(st .primary.live)" == false ]] \
    && pass "failback: the A records of this server" || fail "failback: $(cat "${TMP}/out")"
run _sls_disable "$APP" && [[ "$(fake '.dists | length')" == 0 && "$(fake '.apis | length')" == 0 && "$(fake '.certs | length')" == 0 && "$(fake '.cf_functions | length')" == 0 ]] \
    && pass "disable: CloudFront disabled then deleted, API, certificate, edge function gone" || fail "primary disable: $(cat "${TMP}/out")"

echo "--- NAT gateway, uninstall"
run _sls_setup --nat=gateway && NG=$(cfgv .nat_gateway) && [[ "$(fake ".rtbs[\"$(cfgv .route_table)\"].routes[\"0.0.0.0/0\"]")" == "\"${NG}\"" ]] \
    && ! grep -q 'MASQUERADE' "$AWS_UFW_BEFORE" && [[ ! -f "$SLS_SYSCTL" && "$(fake '.instance.srcdst')" == true ]] \
    && pass "NAT gateway: the route moved, the server's NAT undone" || fail "gateway: $(cat "${TMP}/out")"
run _sls_setup --nat=instance && [[ "$(fake '.ngws | length')" == 0 && "$(fake '.eips | length')" == 0 ]] && grep -q MASQUERADE "$AWS_UFW_BEFORE" \
    && pass "back to the server's NAT: the gateway and its address released" || fail "back to instance: $(cat "${TMP}/out")"
run _sls_enable "$APP" --mode=offload --routes=/pdf/ >/dev/null
run _sls_uninstall && fail "uninstalled with an app on Lambda" || { grep -q 'still use Lambda: slsshop' "${TMP}/out" && pass "uninstall refused while an app uses Lambda" || fail "uninstall: $(cat "${TMP}/out")"; }
run _sls_disable "$APP"
python3 - "${FAKE_AWS_STATE}/state.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1])); s["lambda_enis"] = 2; json.dump(s, open(sys.argv[1], "w"))
PY
run _sls_uninstall && fail "uninstall complete while Lambda holds interfaces" || {
    grep -q 'Lambda still holds 2 network interface' "${TMP}/out" && [[ -f "${CIPI_CONFIG}/serverless.json" ]] && [[ "$(fake '.subnets | length')" == 1 ]] \
        && pass "uninstall: partial while Lambda holds its interfaces, state kept" || fail "partial: $(cat "${TMP}/out")"; }
python3 - "${FAKE_AWS_STATE}/state.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1])); s["lambda_enis"] = 0; json.dump(s, open(sys.argv[1], "w"))
PY
run _sls_uninstall && [[ ! -f "${CIPI_CONFIG}/serverless.json" && "$(fake '.subnets | length')" == 0 && "$(fake '.sgs | length')" == 0 && "$(fake '.rtbs | length')" == 0 ]] \
    && [[ "$(fake '.instance.sgs')" == '["sg-base"]' && "$(fake '.instance.srcdst')" == true ]] && cmp -s "$AWS_UFW_BEFORE" "${TMP}/before.orig" \
    && [[ ! -e "$SLS_ETC" && "$(fake '.users | length')" == 0 ]] && pass "uninstall: network, groups, NAT, proxy user and files gone; before.rules as it was" \
    || fail "uninstall: $(cat "${TMP}/out") $(fake '{s: .subnets, g: .sgs, i: .instance, u: (.users | keys)}')"

echo ""
echo "Passed: ${PASS}  Failed: ${FAIL}"
[[ $FAIL -eq 0 ]]
