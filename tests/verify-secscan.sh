#!/bin/bash
# Cipi 6.0.0 — Security Scanner (cipi secscan): each app tested as an attacker
# would and as only its host can; one register of issues per app; reports.
#
# What is real here: secscan.sh, cipi-secscan.py and cipi-secscan-net.sh; a web
# app on 127.0.0.1 over HTTP and TLS (tests/fixtures/secscan-app.py), weak at
# first and then fixed, which Cipi's own checks scan for real — every request
# it receives is written down and read back; the app's files on disk; the
# mount namespace that pins the engines to this server.
# What stands in: the engines (Trivy, Gitleaks, Nuclei, WPScan, Nikto, Semgrep,
# ZAP, composer, WP-CLI) are tests/fixtures/secscan-engine.sh, which writes a
# report in each engine's own format — their parsers are tested, they are not.
# Every command runs under set -euo pipefail, as the cipi binary runs it.
# Run from repo root: bash tests/verify-secscan.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
SRV_PID=""
cleanup() { [[ -n "$SRV_PID" ]] && kill "$SRV_PID" 2>/dev/null; rm -rf "${TMP:?}"; }
trap cleanup EXIT
echo "=== Security Scanner: cipi secscan ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
command -v openssl >/dev/null 2>&1 || { echo "  (openssl not installed)"; exit 1; }
for f in secscan.sh cipi-secscan-net.sh app.sh completion.sh cipi-api-sudoers.sh notifications.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"
python3 -m py_compile "${LIB}/cipi-secscan.py" 2>/dev/null && pass "cipi-secscan.py compiles" || fail "cipi-secscan.py"
rm -f "${LIB}/__pycache__/cipi-secscan"*.pyc 2>/dev/null; rmdir "${LIB}/__pycache__" 2>/dev/null

S="${TMP}/s"; mkdir -p "$S/bin" "$S/stub" "$S/cfg" "$S/log" "$S/data" "$S/cron" "$S/srv" "$S/home"
read -r PH PS PO <<< "$(python3 -c 'import socket
s=[socket.socket() for _ in range(3)]
[x.bind(("127.0.0.1",0)) for x in s]
print(*[x.getsockname()[1] for x in s])')"

# A certificate authority of the test's own, and a certificate for the apps — blog.test is not on it.
( cd "$S/srv" && openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 3 -subj "/CN=Cipi test CA" \
        -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" >/dev/null 2>&1 \
  && openssl req -newkey rsa:2048 -nodes -keyout key.pem -out srv.csr -subj "/CN=shop.test" >/dev/null 2>&1 \
  && printf '%s\n' 'subjectAltName=DNS:shop.test,DNS:api.test,DNS:spa.test' 'basicConstraints=CA:FALSE' 'keyUsage=critical,digitalSignature,keyEncipherment' \
        'extendedKeyUsage=serverAuth' 'subjectKeyIdentifier=hash' 'authorityKeyIdentifier=keyid' > ext \
  && openssl x509 -req -in srv.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out cert.pem -days 60 -extfile ext >/dev/null 2>&1 ) || { echo "  (could not make the test certificates)"; exit 1; }
echo weak > "$S/srv/mode"
python3 "${ROOT}/tests/fixtures/secscan-app.py" "$S/srv" "$PH" "$PS" "$PO" >/dev/null 2>"$S/srv/err.log" &
SRV_PID=$!
for _ in $(seq 50); do [[ -f "$S/srv/ready" ]] && break; sleep 0.1; done
[[ -f "$S/srv/ready" ]] || { echo "  (the test app did not start: $(cat "$S/srv/err.log"))"; exit 1; }

# The apps on disk.
echo '{"shop":{"php":"8.1","domain":"shop.test","aliases":["www.shop.test"]},"blog":{"php":"8.4","domain":"blog.test","custom":true,"framework":"wordpress"},
       "api":{"domain":"api.test","runtime":"node"},"spa":{"domain":"spa.test","runtime":"node"}}' > "$S/cfg/apps.json"
SH="$S/home/shop"; mkdir -p "$SH/current/public" "$SH/current/app" "$SH/shared"
printf '%s\n' 'APP_NAME=Shop' 'APP_ENV=local' 'APP_DEBUG=true' 'APP_KEY=' 'SESSION_SECURE_COOKIE=false' 'DB_PASSWORD="hunter2"' > "$SH/shared/.env"; chmod 644 "$SH/shared/.env"
echo '{"packages":[{"name":"laravel/framework","version":"v10.48.2"},{"name":"guzzlehttp/psr7","version":"2.4.0"}]}' > "$SH/current/composer.lock"
echo '{"require":{"laravel/framework":"^10.0"}}' > "$SH/current/composer.json"; echo '{"lockfileVersion":3,"packages":{}}' > "$SH/current/package-lock.json"
echo "-- MySQL dump" > "$SH/current/public/backup.sql"; echo '<?php phpinfo();' > "$SH/current/public/phpinfo.php"; echo x > "$SH/current/notes.txt"; chmod 666 "$SH/current/notes.txt"
BH="$S/home/blog"; mkdir -p "$BH/current/wp-content/uploads/2026" "$BH/shared"
echo '<?php system($_GET["c"]);' > "$BH/current/wp-content/uploads/2026/shell.php"
printf '%s\n' 'WP_ENV=production' 'WP_DEBUG=true' 'AUTH_KEY=short' 'SECURE_AUTH_KEY=put your unique phrase here' > "$BH/shared/.env"; chmod 640 "$BH/shared/.env"
mkdir -p "$S/home/api/current" "$S/home/api/shared" "$S/home/spa/current"; echo 'NODE_ENV=development' > "$S/home/api/shared/.env"; chmod 640 "$S/home/api/shared/.env"
echo '{"waf":{"mode":"off"},"rate":[]}' > "$S/shield.json"
# Logs that are there before the scanner is turned on: old news.
mkdir -p "$S/logs/shop" "$S/logs/api" "$SH/shared/storage/logs"; LL="$SH/shared/storage/logs/laravel.log"; NE="$S/logs/shop/nginx-error.log"
printf '%s\n' '[2026-12-01 08:00:00] production.ERROR: An old failure {"exception":"[object] (RuntimeException(code: 0): An old failure at /home/shop/releases/3/app/Old.php:9)' '[stacktrace]' '#0 {main}' > "$LL"
echo '2026/12/01 08:00:00 [error] 77#77: *1 connect() failed (111: Connection refused) while connecting to upstream, client: 198.51.100.1, server: shop.test, request: "GET /old HTTP/2.0"' > "$NE"

# The engines: one stand-in under each name, with a report in that engine's format.
for e in trivy gitleaks nuclei wpscan nikto semgrep zap.sh composer wp; do install -m 755 "${ROOT}/tests/fixtures/secscan-engine.sh" "$S/bin/$e"; done
REL=$(cd "$SH/current" && pwd -P)
jq -n '{SchemaVersion: 2, Results: [{Target: "composer.lock", Type: "composer", Vulnerabilities: [
        {VulnerabilityID: "CVE-2024-52301", PkgName: "laravel/framework", InstalledVersion: "v10.48.2", FixedVersion: "10.48.23, 11.31.0", Severity: "HIGH", Title: "Environment manipulation via query string", PrimaryURL: "https://avd.aquasec.com/nvd/cve-2024-52301"},
        {VulnerabilityID: "CVE-2026-114509", PkgName: "laravel/framework", InstalledVersion: "v10.48.2", FixedVersion: "10.50.4, 11.56.1, 12.68.0, 13.27.0", Severity: "CRITICAL", Title: "x"},
        {VulnerabilityID: "GHSA-wxmh-65f7-jcvw", PkgName: "guzzlehttp/psr7", InstalledVersion: "2.4.0", FixedVersion: "2.4.5", Severity: "MEDIUM", Title: "Improper header parsing"}]},
      {Target: "package-lock.json", Type: "npm", Vulnerabilities: [{VulnerabilityID: "CVE-2024-4068", PkgName: "braces", InstalledVersion: "3.0.2", FixedVersion: "3.0.3", Severity: "CRITICAL", Title: "Uncontrolled resource consumption"}]}]}' > "$S/stub/trivy.out"
jq -n --arg f "${REL}/config/services.php" '[{Description: "AWS Access Key", StartLine: 12, File: $f, RuleID: "aws-access-token", Secret: "REDACTED", Match: "REDACTED"}]' > "$S/stub/gitleaks.out"
{ jq -cn '{"template-id": "laravel-debug-enabled", info: {name: "Laravel Debug Enabled", severity: "medium", tags: ["laravel", "debug"], classification: {"cve-id": null}}, type: "http", host: "https://shop.test", "matched-at": "https://shop.test/_ignition/health-check", ip: "127.0.0.1"}'
  jq -cn '{"template-id": "CVE-2021-3129", info: {name: "Laravel Ignition RCE", severity: "critical", classification: {"cve-id": ["cve-2021-3129"]}, remediation: "Update facade/ignition"}, "matched-at": "https://shop.test/_ignition/execute-solution", ip: "127.0.0.1"}'
  echo 'not json'; } > "$S/stub/nuclei.out"
jq -n --arg f "${REL}/app/Legacy.php" '{results: [{check_id: "php.lang.security.injection.tainted-sql-string", path: $f, start: {line: 41}, extra: {severity: "ERROR", message: "User data flows into a manually-constructed SQL string", metadata: {cwe: ["CWE-89: SQL Injection"]}}}]}' > "$S/stub/semgrep.out"
jq -n '{host: "shop.test", ip: "127.0.0.1", port: "443", vulnerabilities: [{id: "999103", method: "GET", url: "/", msg: "The X-Content-Type-Options header is not set."}, {id: "001675", method: "GET", url: "/admin/", msg: "/admin/: This might be interesting."}]}' > "$S/stub/nikto.out"
jq -n '{site: [{"@name": "https://shop.test", alerts: [
        {pluginid: "40012", name: "Cross Site Scripting (Reflected)", riskcode: "3", confidence: "2", solution: "<p>Validate all input</p>", cweid: "79", instances: [{uri: "https://shop.test/?q=x", method: "GET", param: "q"}]},
        {pluginid: "10038", name: "Content Security Policy (CSP) Header Not Set", riskcode: "2", cweid: "693", instances: [{uri: "https://shop.test/", method: "GET"}]},
        {pluginid: "10109", name: "Modern Web Application", riskcode: "0", instances: []}]}]}' > "$S/stub/zap.sh.out"
jq -n '{advisories: {"laravel/framework": [{advisoryId: "PKSA-1", packageName: "laravel/framework", title: "Environment manipulation via query string", cve: "CVE-2024-52301", affectedVersions: ">=10.0,<10.48.23", link: "https://example.test/a", severity: "high"}]}, abandoned: []}' > "$S/stub/composer.out"
jq -n '{version: {number: "6.4.2", vulnerabilities: [{title: "WP < 6.4.3 - Admin+ PHP File Upload", fixed_in: "6.4.3", references: {cve: ["2024-31210"]}, cvss: {score: "7.6"}}]}, main_theme: {slug: "twentytwentyfour", vulnerabilities: []},
        plugins: {"contact-form-7": {vulnerabilities: [{title: "Contact Form 7 < 5.8.4 - Arbitrary File Upload", fixed_in: "5.8.4", references: {cve: ["2023-6449"]}, cvss: {score: "6.6"}}]}},
        interesting_findings: [{type: "debug_log", to_s: "Debug Log found: https://blog.test/wp-content/debug.log", url: "https://blog.test/wp-content/debug.log"}, {type: "headers", to_s: "Headers"}], vuln_api: {plan: "free"}}' > "$S/stub/wpscan.out"
echo '[{"version":"6.4.3","update_type":"minor","package_url":"https://example.test/wp.zip"}]' > "$S/stub/wp-core.out"
echo '[{"name":"akismet","status":"active","update":"available","version":"5.3","update_version":"5.3.1"},{"name":"hello","status":"inactive","update":"none","version":"1.7.2","update_version":""}]' > "$S/stub/wp-plugin.out"
echo '[{"name":"twentytwentyfour","status":"active","update":"none","version":"1.0","update_version":""}]' > "$S/stub/wp-theme.out"

printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' PATH=\"$S/bin:\$PATH\"" \
    "export SECSCAN_DIR='$S/data' SECSCAN_CRON='$S/cron/cipi-secscan' SECSCAN_HOME_ROOT='$S/home' SECSCAN_RUNAS=direct SCAN_CRON='$S/cron/cipi-scan' SECSCAN_LOG_ROOT='$S/logs'" \
    "export SECSCAN_HTTP_PORT='$PH' SECSCAN_HTTPS_PORT=\"\${T_HTTPS:-$PS}\" SECSCAN_CONNECT=\"\${T_CONNECT:-127.0.0.1}\" SECSCAN_CA_FILE='$S/srv/ca.pem'" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" "vault_write() { cat > '$S/cfg/'\"\$1\".w && mv -f '$S/cfg/'\"\$1\".w '$S/cfg/'\"\$1\"; }" \
    "app_exists() { jq -e --arg a \"\$1\" 'has(\$a)' '$S/cfg/apps.json' >/dev/null 2>&1; }" \
    "app_get() { jq -r --arg a \"\$1\" --arg k \"\$2\" '.[\$a][\$k] // empty' '$S/cfg/apps.json'; }" \
    "app_tls_files() { [[ \"\$1\" == api ]] && return 1; printf '%s\t%s\n' '$S/srv/cert.pem' '$S/srv/key.pem'; }" \
    "shield_status_json() { cat '$S/shield.json'; }" \
    "log_action() { echo \"\$*\" >> '$S/actions.log'; }" \
    "cipi_notify() { printf '%s|%s|%s\n' \"\${3:-}\" \"\$1\" \"\${2//\$'\\n'/ }\" >> '$S/notify.log'; }" \
    "source '${LIB}/secscan.sh'" \
    "_ss_pkg_install() { echo \"\$1\" >> '$S/pkgs.log'; }" \
    '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
H="source '$S/h.sh';"
ss() { bash -c "$H secscan_command \"\$@\"" _ "$@" 2>&1 < /dev/null; }
ssj() { bash -c "$H secscan_command \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }
fn() { bash -c "$H \"\$@\"" _ "$@" 2>&1 < /dev/null; }
has() { jq -e --arg k "$2" '[.checks[] | select(.status == "fail") | .key] | index($k) != null' <<< "$1" >/dev/null; }
passed() { jq -e --arg i "$2" '[.checks[] | select(.status == "pass") | .id] | index($i) != null' <<< "$1" >/dev/null; }
code_of() { jq -r --arg k "$2" '[.checks[] | select(.key == $k)][0].issue // ""' <<< "$1"; }

echo "--- off, on, settings"
j=$(ssj list --json); jq -e '(.apps | length) == 4 and (.apps | all(.enabled == false)) and ([.apps[].kind] == ["node", "wordpress", "laravel", "node"]) and (.tools.engines | length) == 9 and .tools.profiles == ["quick", "standard", "deep", "pentest"]' <<< "$j" >/dev/null \
    && pass "list --json: every app with its type, off; the engines and the profiles" || fail "list: $(jq -c '[.apps[] | {app, kind, enabled}]' <<< "$j")"
o=$(ss shop scan); [[ "$o" == *"The Security Scanner is off for 'shop': cipi secscan shop on"* ]] && pass "a scan of an app that has it off: refused" || fail "scan off: $o"
o=$(ss nope); [[ "$o" == *"App 'nope' not found"* ]] && pass "an app that is not there: said" || fail "nope: $o"
o=$(ss shop on --engines=some); [[ "$o" == *"--engines is all, standard or none"* ]] || fail "on --engines=some taken: $o"
for bad in "--profile=pentest" "--profile=fast" "--schedule=hourly" "--at=25:00" "--notify=sometimes" "--min-severity=info" "--schedule=monthly --day=31" "--schedule=weekly --day=someday"; do
    # shellcheck disable=SC2086
    o=$(ss shop on $bad --engines=none 2>&1); [[ "$o" == *"[ERROR]"* ]] || fail "on ${bad} taken: $o"
done
jq -e '.shop.secscan == null or (.shop.secscan.enabled // false) == false' "$S/cfg/apps.json" >/dev/null && pass "on with a profile, schedule, time, day or notification that is none of them: refused (pentest is never a scheduled profile)" || fail "bad on left it on"
o=$(ss shop on)
[[ "$o" == *"Installing the engines (all)"*"The Security Scanner is on for 'shop' (Laravel): profile standard, weekly, "*"cipi secscan shop scan"* ]] && jq -e '.shop.secscan | .enabled and .profile == "standard" and .schedule == "weekly" and .notify == "issues" and .min_severity == "low" and (.since | test("^20"))' "$S/cfg/apps.json" >/dev/null \
    && pass "on: standard profile, a scan a week, a notification when something new is found" || fail "on: $o"
[[ "$(sort "$S/pkgs.log" | paste -sd' ')" == "sec-gitleaks sec-nikto sec-nuclei sec-semgrep sec-trivy sec-zap" ]] && pass "turning it on installs the engines (cipi package) — WPScan and WP-CLI only where an app is WordPress" || fail "packages: $(cat "$S/pkgs.log" | paste -sd' ')"
grep -q 'nuclei .*-ut -ud ' "$S/stub/calls.log" && ! grep -q 'nuclei .*-duc.* -ut' "$S/stub/calls.log" && grep -q 'wpscan --update' "$S/stub/calls.log" && [[ -d "$S/data/.home/nuclei-templates/http" ]] && pass "and brings in what they read: Nuclei's templates, WPScan's database" || fail "tools update: $(cat "$S/stub/calls.log")"
line=$(grep ' secscan shop scan --scheduled' "$S/cron/cipi-secscan" || true)
[[ "$line" =~ ^[0-9]+\ [1-4]\ \*\ \*\ [0-6]\ root\ /usr/local/bin/cipi\ secscan\ shop\ scan\ --scheduled ]] && grep -q 'cipi secscan tools update' "$S/cron/cipi-secscan" && pass "a cron line of the app's own, at night, at a time of its own — and the engines' data once a week" || fail "cron: $(cat "$S/cron/cipi-secscan" 2>&1)"
: > "$S/pkgs.log"; ss blog on --engines=standard --schedule=off >/dev/null
[[ "$(sort "$S/pkgs.log" | paste -sd' ')" == "sec-gitleaks sec-nuclei sec-trivy sec-wpscan wp-cli" ]] && ! grep -q 'secscan blog scan' "$S/cron/cipi-secscan" && pass "a WordPress app with --engines=standard --schedule=off: the standard engines with WPScan and WP-CLI, no cron line" || fail "blog on: $(paste -sd' ' "$S/pkgs.log")"
ss api on --engines=none >/dev/null; ss spa on --engines=none --profile=quick >/dev/null
o=$(ss shop set schedule=daily at=03:30); [[ "$o" == *"daily at 03:30"* ]] && grep -q '^30 3 \* \* \* root /usr/local/bin/cipi secscan shop scan' "$S/cron/cipi-secscan" && pass "set schedule=daily at=03:30" || fail "daily: $o"
o=$(ss shop set schedule=weekly day=mon at=04:05); [[ "$o" == *"weekly, Monday 04:05"* ]] && grep -q '^5 4 \* \* 1 root' "$S/cron/cipi-secscan" && pass "set schedule=weekly day=mon at=04:05" || fail "weekly: $o"
o=$(ss shop set schedule=monthly day=12); [[ "$o" == *"monthly, day 12 at 04:05"* ]] && grep -q '^5 4 12 \* \* root' "$S/cron/cipi-secscan" && pass "set schedule=monthly day=12" || fail "monthly: $o"
o=$(ss shop set profile=pentest); [[ "$o" == *"pentest is run by hand"* ]] && pass "set profile=pentest: refused — it submits the app's forms, so it is not scheduled" || fail "set pentest: $o"
o=$(ss shop set colour=red); [[ "$o" == *"is not a setting"* ]] && pass "an unknown setting: refused" || fail "set unknown: $o"
ss shop set schedule=weekly >/dev/null

echo "--- a quick scan of a weak Laravel app: Cipi's own checks"
: > "$S/srv/requests.log"
o=$(ss shop scan --profile=quick)
r=$(ssj shop report --json)
[[ "$o" == *"Security scan of shop (Laravel, shop.test)"*"Grade F (0/100)"*"CRITICAL"*"SHOP-"* ]] && jq -e '.schema == 1 and .app == "shop" and .kind == "laravel" and .profile == "quick" and .grade == "F" and .score == 0 and (.id | test("^[0-9]{8}-[0-9]{6}$")) and (.disclaimer | length) > 20' <<< "$r" >/dev/null \
    && pass "scan --profile=quick: a report, a grade — F for this one" || fail "scan: $(head -5 <<< "$o")"
passed "$r" tls.certificate && passed "$r" tls.protocols && pass "TLS: the certificate is valid for the domain (as a browser checks it), no old protocol" || fail "tls pass: $(jq -c '[.checks[] | select(.id | startswith("tls"))] | map({id, status, evidence})' <<< "$r")"
has "$r" tls.redirect && has "$r" tls.hsts && pass "HTTP is not redirected to HTTPS, no HSTS: found" || fail "tls.redirect/hsts"
has "$r" headers.nosniff && has "$r" headers.frame && has "$r" headers.csp && has "$r" headers.referrer && has "$r" headers.version && has "$r" headers.mixed && pass "missing security headers, versions in Server and X-Powered-By, a script over HTTP: found" || fail "headers"
jq -e '[.checks[] | select(.key == "cookies.flags")][0] | .severity == "medium" and (.evidence | contains("laravel_session")) and (.evidence | contains("HttpOnly")) and (.evidence | contains("XSRF-TOKEN: no Secure/SameSite"))' <<< "$r" >/dev/null && pass "the session cookie without Secure, HttpOnly, SameSite: found (XSRF-TOKEN is not asked to be HttpOnly)" || fail "cookies: $(jq -c '[.checks[] | select(.key == "cookies.flags")][0]' <<< "$r")"
jq -e '[.checks[] | select(.key == "cors.origin")][0].severity == "high"' <<< "$r" >/dev/null && has "$r" host.forwarded && has "$r" http.trace && pass "CORS that reflects any origin with credentials (high), links built from X-Forwarded-Host, TRACE: found" || fail "cors/host/trace"
has "$r" "exposure:/.env" && has "$r" "exposure:/backup.sql" && has "$r" "exposure:/composer.json" && jq -e '[.checks[] | select(.key == "exposure:/.env")][0] | .severity == "critical" and (.evidence | test("GET /.env → 200, [0-9]+ bytes")) and (.evidence | contains("hunter2") | not) and (.remedy | contains("cipi shield shop block add /.env"))' <<< "$r" >/dev/null \
    && pass "the .env, a database dump and composer.json can be downloaded: found — the evidence is the request, never the file's content" || fail "exposure: $(jq -c '[.checks[] | select(.id == "exposure.files") | {key, evidence}]' <<< "$r")"
[[ "$(jq '[.checks[] | select(.id == "exposure.files" and .status == "fail")] | length' <<< "$r")" == 3 ]] && pass "and nothing else: an error page that names the path is not the file" || fail "exposure false positives: $(jq -c '[.checks[] | select(.id == "exposure.files" and .status == "fail") | .key]' <<< "$r")"
has "$r" "surface:/_ignition/health-check" && has "$r" "surface:/telescope" && [[ "$(jq '[.checks[] | select(.id == "surface.debug" and .status == "fail")] | length' <<< "$r")" == 2 ]] && pass "Laravel's own: Ignition answers (critical), Telescope is public — Horizon, Pulse, Debugbar are not" || fail "surface: $(jq -c '[.checks[] | select(.id == "surface.debug") | .key]' <<< "$r")"
has "$r" exposure.listing && has "$r" exposure.sourcemaps && pass "a folder that lists its files, source maps beside the scripts: found" || fail "listing/sourcemaps"
has "$r" errors.disclosure && has "$r" input.reflected && has "$r" input.sql && has "$r" input.redirect && pass "stack traces in error pages, input echoed with its quotes, a quote that breaks a query, an open redirect: found" || fail "input: $(jq -c '[.checks[] | select(.category == "injection") | {key, status}]' <<< "$r")"
jq -e '[.checks[] | select(.key == "input.sql")][0].evidence | test("SQLSTATE")' <<< "$r" >/dev/null && jq -e '[.checks[] | select(.key == "input.redirect")][0].evidence | test("next=")' <<< "$r" >/dev/null && pass "each with what was asked and what came back" || fail "evidence"
has "$r" php.version && jq -e '[.checks[] | select(.key == "php.version")][0] | .severity == "high" and (.title | contains("PHP 8.1")) and (.title | contains("2025-12-31"))' <<< "$r" >/dev/null && pass "from the inside: PHP 8.1 gets no security fixes any more (high)" || fail "php.version"
has "$r" laravel.debug && has "$r" laravel.key && has "$r" laravel.environment && has "$r" laravel.session-secure && has "$r" laravel.version \
    && jq -e '[.checks[] | select(.key == "laravel.version")][0].title | test("Laravel 10 gets no security fixes any more \\(since 2025-02-04\\)")' <<< "$r" >/dev/null \
    && pass "Laravel's settings: APP_DEBUG on, APP_KEY empty (critical), APP_ENV local, the session cookie over HTTP, Laravel 10 past its security fixes" || fail "laravel: $(jq -c '[.checks[] | select(.category == "laravel") | {key, status}]' <<< "$r")"
has "$r" files.env-mode && has "$r" files.writable && has "$r" files.webroot && jq -e '[.checks[] | select(.key == "files.webroot")][0].evidence | (contains("backup.sql") and contains("phpinfo.php"))' <<< "$r" >/dev/null && pass "its files: a .env every user can read, a world-writable file, a dump and phpinfo in the web root" || fail "files"
passed "$r" posture.https && has "$r" posture.waf && has "$r" posture.rate-limit && has "$r" posture.malware-scan && has "$r" posture.backups && pass "its protection, as Cipi knows it: no WAF, no rate limit, no malware scan, no backups" || fail "posture"
! jq -r '.. | strings' <<< "$r" | grep -q 'hunter2\|c2VjcmV0' && pass "no secret of the app is in the report" || fail "a secret is in the report"
m=$(awk '{print $1}' "$S/srv/requests.log" | sort -u | paste -sd' '); n=$(wc -l < "$S/srv/requests.log")
[[ "$m" == "GET TRACE" ]] && ! grep -vq ' shop\.test ' "$S/srv/requests.log" && ! grep -vq '| cipi-secscan/' "$S/srv/requests.log" && (( n > 60 && n < 200 )) && [[ "$(jq '.summary.requests' <<< "$r")" -ge "$n" ]] \
    && pass "what the app received: ${n} requests, GET and one TRACE, all to shop.test, all saying who they are (cipi-secscan) — nothing that writes" || fail "requests: methods=$m n=$n"
jq -e '.engines | length >= 6 and .[0].id == "builtin" and .[0].ran and ([.[1:][] | .ran] | any | not) and ([.[] | select(.id == "trivy")][0].note | contains("not part of the quick profile"))' <<< "$r" >/dev/null && pass "quick runs no engine, and the report says so of each" || fail "engines quick: $(jq -c '.engines | map({id, ran, note})' <<< "$r")"
o=$(T_CONNECT=203.0.113.9 ss shop scan --profile=quick); [[ "$o" == *"connects to this server only"* ]] && pass "an address that is not this server's own: the scanner refuses to connect" || fail "connect: $o"

echo "--- the register"
j=$(ssj shop issues --json); n=$(jq '.issues | length' <<< "$j")
jq -e '(.issues | all(.status == "open" and .seen == 1 and (.code | test("^SHOP-[0-9]+$")))) and .counts.critical >= 4 and (.issues[0].severity == "critical") and .last.grade == "F"' <<< "$j" >/dev/null && [[ "$n" == "$(jq '.summary.failed' <<< "$r")" && "$(jq '.summary.new' <<< "$r")" == "$n" ]] \
    && pass "every finding is an issue with a code (SHOP-1…), open, the worst first: ${n} of them" || fail "issues: n=$n failed=$(jq '.summary.failed' <<< "$r")"
[[ "$(ss shop issues)" == *"CODE"*"SEVERITY"*"SHOP-"*"critical"*"open"* ]] && pass "the same as a table" || fail "issues table"
CSP=$(code_of "$r" headers.csp); TRC=$(code_of "$r" http.trace); ENVX=$(code_of "$r" "exposure:/.env"); PHPV=$(code_of "$r" php.version)
o=$(ss shop issue "$ENVX"); [[ "$o" == *"$ENVX"*"environment file"*"Severity"*"critical"*"Evidence"*"GET /.env"*"Fix"* ]] && pass "issue <code>: what, how bad, the evidence, the fix" || fail "issue show: $o"
o=$(ss shop issue "$CSP" ack --note="next sprint"); [[ "$o" == *"${CSP}: ack"* ]] && pass "issue <code> ack --note=" || fail "ack: $o"
o=$(ss shop issue "$TRC" false-positive); [[ "$o" == *"needs its reason"* ]] && pass "a false positive without its reason: refused" || fail "fp no note: $o"
o=$(ss shop issue "$TRC" false-positive --note="the balancer answers TRACE, not the app"); [[ "$o" == *"${TRC}: false positive"* ]] && pass "issue <code> false-positive --note=" || fail "fp: $o"
o=$(ss shop issue SHOP-999 ack); [[ "$o" == *"no issue SHOP-999"* ]] && pass "a code that is not there: said" || fail "no code: $o"
o=$(ss shop issue "$CSP" bananas); [[ "$o" == *"An issue is: ack, fixed, false-positive, reopen"* ]] && pass "an action that is none of them: refused" || fail "bad action: $o"
ss shop scan --profile=quick >/dev/null; r2=$(ssj shop report --json); j=$(ssj shop issues --status=all --json)
jq -e '.summary.new == 0 and .summary.reopened == 0 and .summary.fixed == 0' <<< "$r2" >/dev/null && jq -e --arg c "$CSP" --arg t "$TRC" '([.issues[] | select(.code == $c)][0] | .status == "ack" and .seen == 2 and .note == "next sprint") and ([.issues[] | select(.code == $t)][0] | .status == "false_positive") and (.issues | map(select(.status == "open")) | all(.seen == 2))' <<< "$j" >/dev/null \
    && pass "a second scan finds the same: nothing new, every issue seen twice — the decisions (ack, false positive) are kept" || fail "second scan: $(jq -c '.summary' <<< "$r2")"
jq -e --arg t "$TRC" '[.checks[] | select(.issue == $t)][0].issue_status == "false_positive"' <<< "$r2" >/dev/null && [[ "$(ssj shop issues --json | jq --arg t "$TRC" '[.issues[] | select(.code == $t)] | length')" == 0 ]] && [[ "$(ssj shop issues --status=false-positive --json | jq '.issues | length')" == 1 ]] \
    && pass "a false positive is out of the open issues and of the grade; --status=false-positive lists it" || fail "fp listing"
[[ "$(ssj shop issues --severity=critical --json | jq '[.issues[].severity] | unique')" == '[
  "critical"
]' ]] && pass "issues --severity=critical" || fail "severity filter"

echo "--- fixed, and back"
echo hard > "$S/srv/mode"
printf '%s\n' 'APP_ENV=production' 'APP_DEBUG=false' 'APP_KEY=base64:MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY=' 'SESSION_SECURE_COOKIE=true' > "$SH/shared/.env"; chmod 640 "$SH/shared/.env"
rm -f "$SH/current/public/backup.sql" "$SH/current/public/phpinfo.php"; chmod 644 "$SH/current/notes.txt"
echo '{"waf":{"mode":"block"},"rate":[{"path":"/login"}]}' > "$S/shield.json"; touch "$S/cron/cipi-scan" "$S/cfg/backup.json"
o=$(ss shop scan --profile=quick); r3=$(ssj shop report --json)
jq -e '.grade == "C" and .score == 67 and .summary.new == 0 and .summary.fixed >= 30 and .summary.critical == 0 and .summary.high == 1 and .summary.medium == 1 and .summary.low == 0 and ([.checks[] | select(.status == "fail") | .key] | sort) == ["laravel.version", "php.version"]' <<< "$r3" >/dev/null \
    && pass "the app is fixed: every issue but two is no longer found — $(jq '.summary.fixed' <<< "$r3") fixed by the scan, grade C (67): PHP 8.1 and Laravel 10 are still there" || fail "fixed: $(jq -c '{grade, score, summary, f: [.checks[] | select(.status == "fail") | .key]}' <<< "$r3")"
j=$(ssj shop issues --status=all --json)
jq -e --arg c "$CSP" --arg t "$TRC" --arg e "$ENVX" '([.issues[] | select(.code == $c)][0] | .status == "fixed" and (.fixed_at | test("^20"))) and ([.issues[] | select(.code == $e)][0] | .status == "fixed" and (.history | map(.event) == ["found", "fixed"])) and ([.issues[] | select(.code == $t)][0].status == "false_positive")' <<< "$j" >/dev/null \
    && pass "the known one too; the false positive stays what it was; each issue keeps its history" || fail "fixed states"
passed "$r3" tls.redirect && passed "$r3" tls.hsts && passed "$r3" cookies.flags && passed "$r3" cors.origin && passed "$r3" input.reflected && passed "$r3" input.sql && passed "$r3" exposure.files && passed "$r3" surface.debug && passed "$r3" laravel.debug && passed "$r3" posture.waf && passed "$r3" posture.backups \
    && pass "and the same checks now pass: redirect, HSTS, cookies, CORS, escaping, no file served, no debug tool, APP_DEBUG off, the WAF blocking, backups" || fail "passes: $(jq -c '[.checks[] | select(.status != "pass") | {id, status}]' <<< "$r3")"
[[ "$o" == *"Grade C (67/100)"*"HIGH"*"PHP 8.1"* ]] && pass "the report in words" || fail "text: $(head -8 <<< "$o")"
o=$(ss shop issue "$PHPV" fixed --note="moved to 8.4"); ss shop scan --profile=quick >/dev/null; j=$(ssj shop issues --status=all --json)
jq -e --arg p "$PHPV" '[.issues[] | select(.code == $p)][0] | .status == "open" and .reopened == 1 and ([.history[].event] | index("marked fixed") != null and index("reopened") != null)' <<< "$j" >/dev/null && [[ "$(ssj shop report --json | jq -c '.reopened')" == "[\"$PHPV\"]" ]] \
    && pass "an issue someone marks fixed and the next scan still finds: open again, and the report says reopened" || fail "marked fixed: $(jq -c --arg p "$PHPV" '[.issues[] | select(.code == $p)][0] | {status, reopened}' <<< "$j")"
echo weak > "$S/srv/mode"; : > "$S/notify.log"; ss shop set profile=quick >/dev/null
ss shop scan --scheduled >/dev/null 2>&1; r4=$(ssj shop report --json); j=$(ssj shop issues --status=all --json)
jq -e --arg c "$CSP" --arg e "$ENVX" '([.issues[] | select(.code == $c)][0] | .status == "open" and .reopened == 1) and ([.issues[] | select(.code == $e)][0] | .status == "open" and .reopened == 1 and .seen == 3)' <<< "$j" >/dev/null && jq -e '.summary.reopened >= 15 and .summary.new == 0 and .trigger == "schedule"' <<< "$r4" >/dev/null \
    && pass "the weak app comes back, found by the scheduled scan (the app's own profile): the issues that were fixed are open again, with their old codes — a regression, not a new issue" || fail "regression: $(jq -c '.summary' <<< "$r4")"
grep -q '^secscan_issue|Security scan of shop: [0-9]* new issue(s), the worst critical — grade ' "$S/notify.log" && grep -q "${ENVX}  The environment file" "$S/notify.log" && grep -q 'cipi secscan shop report' "$S/notify.log" \
    && pass "a scheduled scan that finds new or reopened issues notifies: how many, the worst, each with its code" || fail "notify: $(cat "$S/notify.log" | cut -c1-300)"

echo "--- notifications"
: > "$S/notify.log"; ss shop scan --scheduled >/dev/null 2>&1
[[ ! -s "$S/notify.log" ]] && pass "a scheduled scan with nothing new: no notification (notify=issues)" || fail "notify none: $(cat "$S/notify.log")"
ss shop set notify=always >/dev/null; ss shop scan --scheduled >/dev/null 2>&1
grep -q '^secscan_report|Security scan of shop: grade F, nothing new' "$S/notify.log" && pass "notify=always: a report after every scheduled scan" || fail "notify always: $(cat "$S/notify.log")"
: > "$S/notify.log"; ss shop set notify=issues min_severity=critical >/dev/null; echo hard > "$S/srv/mode"; ss shop scan --scheduled >/dev/null 2>&1; echo '{"waf":{"mode":"off"},"rate":[]}' > "$S/shield.json"
ss shop scan --scheduled >/dev/null 2>&1
[[ ! -s "$S/notify.log" ]] && [[ "$(ssj shop report --json | jq '.summary.reopened')" -ge 1 ]] && pass "min_severity=critical: low issues that come back do not notify" || fail "min severity: $(cat "$S/notify.log")"
ss shop set min_severity=low >/dev/null; : > "$S/notify.log"; ss shop scan --profile=quick >/dev/null; [[ ! -s "$S/notify.log" ]] && pass "a scan by hand does not notify" || fail "manual notified"
ss shop scan --profile=quick --notify >/dev/null; grep -q '^secscan_report|' "$S/notify.log" && pass "…unless asked: scan --notify" || fail "manual --notify: $(cat "$S/notify.log")"
grep -q '^secscan_issue|Security|' "${LIB}/notifications.sh" && grep -q '^secscan_report|Security|' "${LIB}/notifications.sh" && grep -q 'local urgent=.* secscan_issue ' "${LIB}/notifications.sh" && pass "secscan_issue (urgent) and secscan_report are notification triggers" || fail "triggers"

echo "--- the engines"
echo '{"waf":{"mode":"block"},"rate":[{"path":"/login"}]}' > "$S/shield.json"; : > "$S/stub/calls.log"
o=$(ss shop scan --profile=standard); r=$(ssj shop report --json)
jq -e '[.engines[] | select(.ran) | .id] == ["builtin", "trivy", "gitleaks", "nuclei"] and ([.engines[] | select(.id == "nikto")][0].note | contains("not part of the standard profile")) and ([.engines[].id] | index("composer") == null and index("wpscan") == null)' <<< "$r" >/dev/null \
    && pass "standard: Trivy, Gitleaks and Nuclei run; Nikto, Semgrep and ZAP wait for their profile; composer audit is not run where Trivy reads the same lock file; WPScan is for WordPress" || fail "standard engines: $(jq -c '.engines | map({id, ran, note})' <<< "$r")"
has "$r" "dep:laravel/framework" && has "$r" "dep:guzzlehttp/psr7" && has "$r" "dep:braces" \
    && jq -e '([.checks[] | select(.key == "dep:braces")][0] | .severity == "critical" and .source == "trivy" and .category == "dependencies" and .ref == "CVE-2024-4068" and (.remedy == "Update braces to 3.0.3 or later") and (.evidence | contains("package-lock.json")) and (.title == "braces 3.0.2: 1 known vulnerability, the worst critical"))
        and ([.checks[] | select(.key == "dep:laravel/framework")][0] | (.title == "laravel/framework 10.48.2: 2 known vulnerabilities, the worst critical") and (.remedy == "Update laravel/framework to 10.50.4 or later") and (.evidence | contains("CVE-2026-114509, CVE-2024-52301")))' <<< "$r" >/dev/null \
    && pass "Trivy's report: one issue for a vulnerable package however many its advisories — the worst of them, and the version of its own major that fixes them all" || fail "trivy: $(jq -c '[.checks[] | select(.source == "trivy")]' <<< "$r")"
grep -q "^trivy fs --scanners vuln --format json --output .*/out/trivy.json --cache-dir .*/.home/.cache/trivy --quiet --skip-dirs node_modules .*/.work/shop/lock\$" "$S/stub/calls.log" && pass "Trivy is given a copy of the lock files, not the app's folder" || fail "trivy call: $(grep '^trivy' "$S/stub/calls.log")"
jq -e '[.checks[] | select(.source == "gitleaks")][0] | .key == "secret:aws-access-token:config/services.php" and .severity == "high" and (.evidence | contains("line 12")) and (.title | contains("AWS Access Key"))' <<< "$r" >/dev/null && grep -q '^gitleaks detect --source .* --no-git --redact --config ' "$S/stub/calls.log" \
    && pass "Gitleaks' report: a secret in the code, by file and line — run with --redact, so the secret itself is never in the report" || fail "gitleaks: $(jq -c '[.checks[] | select(.source == "gitleaks")]' <<< "$r")"
jq -e '([.checks[] | select(.source == "nuclei")] | length) == 2 and ([.checks[] | select(.source == "nuclei" and .severity == "critical")][0] | .ref == "CVE-2021-3129" and (.title == "Laravel Ignition RCE") and (.evidence | contains("/_ignition/execute-solution")))' <<< "$r" >/dev/null \
    && grep -q '^nuclei -duc -nc -ni -ud .*/nuclei-templates -u https://shop.test -tags misconfig,exposure,takeover,laravel,php -etags intrusive,dos,fuzz,bruteforce,brute-force -severity low,medium,high,critical -rate-limit 30 ' "$S/stub/calls.log" \
    && pass "Nuclei's report (a line that is not JSON is skipped); it is given the app's own URL, the tags of a Laravel app, a rate limit — no intrusive, flooding or password-guessing template, no out-of-band server (-ni)" || fail "nuclei: $(grep '^nuclei' "$S/stub/calls.log" | tail -1)"
[[ ! -d "$S/data/.work/shop" ]] && pass "the work folder (lock files, the engines' raw output) is gone when the scan ends" || fail "work dir left"
echo weak > "$S/srv/mode"; ss shop scan --profile=standard >/dev/null; r=$(ssj shop report --json)
has "$r" "surface:/_ignition/health-check" && [[ "$(jq '[.checks[] | select(.source == "nuclei")] | length' <<< "$r")" == 1 ]] && pass "what Cipi's own check found at an address (Ignition), Nuclei's finding at the same address does not repeat" || fail "dedup: $(jq -c '[.checks[] | select(.source == "nuclei") | .evidence]' <<< "$r")"
echo hard > "$S/srv/mode"; ss shop scan --profile=standard >/dev/null
before=$(ssj shop issues --json | jq '[.issues[] | select(.source == "trivy")] | length')
ss shop scan --profile=quick >/dev/null; [[ "$(ssj shop issues --json | jq '[.issues[] | select(.source == "trivy" and .status == "open")] | length')" == "$before" && "$before" == 3 ]] && pass "a quick scan after it: what an engine found stays open — only the one that found it can say it is gone" || fail "quick resolved engines"
touch "$S/stub/trivy.fail"; ss shop scan --profile=standard >/dev/null; r=$(ssj shop report --json)
jq -e '[.engines[] | select(.id == "trivy")][0] | .ran == false and (.note | contains("it broke"))' <<< "$r" >/dev/null && [[ "$(ssj shop issues --json | jq '[.issues[] | select(.source == "trivy" and .status == "open")] | length')" == 3 ]] && jq -e '[.engines[] | select(.id == "gitleaks")][0].ran' <<< "$r" >/dev/null \
    && pass "an engine that breaks: the report says why, its issues are not called fixed, the other engines run" || fail "engine fail: $(jq -c '.engines | map({id, ran, note})' <<< "$r")"
rm -f "$S/stub/trivy.fail" "$S/bin/trivy"; ss shop scan --profile=standard >/dev/null; r=$(ssj shop report --json)
jq -e '([.engines[] | select(.id == "trivy")][0] | .ran == false and (.note | contains("not installed — cipi package install sec-trivy"))) and ([.engines[] | select(.id == "composer")][0] | .ran and .findings == 1)' <<< "$r" >/dev/null && has "$r" "dep:laravel/framework" && jq -e '[.checks[] | select(.key == "dep:laravel/framework")][0] | .source == "composer" and (.remedy == "Update laravel/framework to 10.48.23 or later") and .ref == "CVE-2024-52301"' <<< "$r" >/dev/null \
    && [[ "$(ssj shop issues --status=all --json | jq '[.issues[] | select(.key == "dep:laravel/framework")] | length')" == 1 ]] \
    && pass "without Trivy: the report says what to install, and composer audit takes over — the same package is the same issue, not a second one" || fail "composer fallback: $(jq -c '.engines | map({id, ran, note})' <<< "$r")"
install -m 755 "${ROOT}/tests/fixtures/secscan-engine.sh" "$S/bin/trivy"; echo '{"SchemaVersion":2,"Results":[]}' > "$S/stub/trivy.out"; ss shop scan --profile=standard >/dev/null
[[ "$(ssj shop issues --status=all --json | jq -c '[.issues[] | select(.key | startswith("dep:")) | .status] | unique')" == '["fixed"]' ]] && pass "Trivy runs again and finds nothing: the dependencies' issues are fixed" || fail "trivy clean: $(ssj shop issues --status=all --json | jq -c '[.issues[] | select(.key | startswith("dep:")) | {key, status}]')"
ss shop scan --profile=deep >/dev/null; r=$(ssj shop report --json)
jq -e '([.engines[] | select(.ran) | .id] | index("nikto") != null and index("semgrep") != null and index("zap") == null) and ([.checks[] | select(.source == "semgrep")][0] | .severity == "high" and .ref == "CWE-89" and (.evidence | contains("app/Legacy.php, line 41")))
        and ([.checks[] | select(.source == "nikto")] | length == 2 and (map(.severity) | sort) == ["low", "medium"])' <<< "$r" >/dev/null && grep -q '^semgrep scan --config p/php --json --quiet --metrics off ' "$S/stub/calls.log" && grep -q '^nikto -h https://shop.test -Format json ' "$S/stub/calls.log" \
    && pass "deep: + Nikto and Semgrep (the PHP rules for a Laravel app, no metrics sent)" || fail "deep: $(jq -c '.engines | map({id, ran, note})' <<< "$r")"
o=$(ss shop scan --profile=pentest); [[ "$o" == *"submits its forms, on the live app. --yes to go ahead"* ]] && ! grep -q '^zap.sh' "$S/stub/calls.log" && pass "pentest without --yes: not run — it says what ZAP's active scan does" || fail "pentest no yes: $o"
ss shop scan --profile=pentest --yes >/dev/null; r=$(ssj shop report --json)
jq -e '.profile == "pentest" and ([.checks[] | select(.source == "zap")] | length == 2 and ([.[] | select(.severity == "high")][0] | .ref == "CWE-79" and .key == "zap:40012" and (.evidence | contains("/?q=x (q)")) and (.remedy == "Validate all input")))' <<< "$r" >/dev/null && grep -q '^zap.sh -dir .*/out/zap-home -cmd -quickurl https://shop.test -quickout ' "$S/stub/calls.log" \
    && pass "pentest --yes: + OWASP ZAP's spider and active scan; its informational alerts are left out" || fail "zap: $(jq -c '[.checks[] | select(.source == "zap")]' <<< "$r")"

echo "--- by type of app"
echo weak > "$S/srv/mode"; : > "$S/stub/calls.log"
ss blog scan --profile=standard >/dev/null; r=$(ssj blog report --json)
jq -e '.kind_label == "WordPress" and ([.checks[] | select(.key == "tls.certificate")][0] | .status == "fail" and .severity == "high" and (.title == "Browsers do not trust the certificate"))' <<< "$r" >/dev/null && pass "WordPress: a certificate that is not for the app's domain is found (high)" || fail "blog tls: $(jq -c '[.checks[] | select(.key == "tls.certificate")][0]' <<< "$r")"
has "$r" wp.xmlrpc && has "$r" wp.users && has "$r" wp.generator && has "$r" "exposure:/wp-content/debug.log" && has "$r" "surface:/readme.html" && jq -e '[.checks[] | select(.key == "exposure.listing")][0].evidence | contains("/wp-content/uploads/")' <<< "$r" >/dev/null \
    && pass "over HTTP: XML-RPC on, user names listed, the version in the pages, debug.log served, readme.html, uploads listing their files" || fail "wp http: $(jq -c '[.checks[] | select(.status == "fail") | .key]' <<< "$r")"
has "$r" wp.debug && has "$r" wp.file-edit && has "$r" wp.salts && has "$r" wp.uploads-code && jq -e '([.checks[] | select(.key == "wp.uploads-code")][0] | .severity == "high" and (.evidence | contains("2026/shell.php"))) and ([.checks[] | select(.key == "wp.salts")][0].evidence | (contains("AUTH_KEY") and contains("NONCE_SALT") and (contains("short") | not)))' <<< "$r" >/dev/null \
    && pass "from the inside: WP_DEBUG printing, files editable from wp-admin, weak salts (named, never shown), a PHP file among the uploads" || fail "wp inside"
has "$r" wp.updates && has "$r" "wp:plugin:akismet" && has "$r" wp.inactive-plugins && passed "$r" wp.theme-updates && jq -e '[.checks[] | select(.key == "wp.updates")][0] | .severity == "high" and (.title | contains("6.4.3"))' <<< "$r" >/dev/null \
    && grep -q '^wp --path=.*/home/blog/current --skip-plugins --skip-themes --no-color core check-update --format=json' "$S/stub/calls.log" \
    && pass "with WP-CLI: a maintenance release waiting (high), a plugin to update, an inactive plugin — asked without loading the plugins' code" || fail "wp cli: $(grep '^wp ' "$S/stub/calls.log" | head -2)"
jq -e '([.engines[] | select(.id == "wpscan")][0].ran) and ([.checks[] | select(.source == "wpscan")] | length == 3) and ([.checks[] | select(.source == "wpscan" and (.title | contains("Contact Form 7")))][0] | .severity == "medium" and .ref == "CVE-2023-6449")
        and ([.checks[] | select(.source == "wpscan" and (.title | startswith("WordPress 6.4.2")))][0] | .severity == "high" and .ref == "CVE-2024-31210")' <<< "$r" >/dev/null && grep -q '^wpscan --url https://blog.test --format json ' "$S/stub/calls.log" \
    && grep -q '^nuclei .* -tags misconfig,exposure,takeover,wordpress,wp,php ' "$S/stub/calls.log" \
    && pass "WPScan's report: WordPress' and a plugin's known vulnerabilities, by CVSS, a debug log; Nuclei with WordPress' tags" || fail "wpscan: $(jq -c '[.checks[] | select(.source == "wpscan") | {title, severity, ref}]' <<< "$r")"
ss api scan --profile=quick >/dev/null; r=$(ssj api report --json)
jq -e '.kind_label == "Node.js" and ([.checks[] | select(.key == "posture.https")][0] | .status == "fail" and .severity == "high") and ([.checks[] | select(.id == "tls.certificate")][0].status == "skip") and ([.checks[] | select(.id == "headers.security")][0].status == "skip")' <<< "$r" >/dev/null \
    && has "$r" "surface:/@vite/client" && has "$r" "exposure:/package.json" && has "$r" node.environment && ! has "$r" php.version \
    && pass "Node: no certificate (high; the TLS checks are skipped, and said so), a Vite dev server answering, package.json served, NODE_ENV=development — and no PHP check" || fail "node: $(jq -c '[.checks[] | select(.status != "pass") | {key, status}]' <<< "$r")"
grep ' api\.test ' "$S/srv/requests.log" | tail -1 | grep -q '.' && pass "an app without a certificate is scanned over HTTP" || fail "api http"
ss spa scan >/dev/null; r=$(ssj spa report --json)
passed "$r" exposure.files && passed "$r" surface.debug && passed "$r" headers.csp && [[ "$(jq '[.checks[] | select(.category == "exposure" and .status == "fail")] | length' <<< "$r")" == 0 ]] \
    && pass "an app that answers 200 to every address (a single-page app): none of 40 made-up files is taken for a real one" || fail "spa: $(jq -c '[.checks[] | select(.status == "fail") | .key]' <<< "$r")"
T_HTTPS="$PO" ss spa scan >/dev/null; r=$(ssj spa report --json)
if jq -e '[.checks[] | select(.key == "tls.protocols")][0] | .status == "fail" and .severity == "medium" and (.evidence | contains("TLS 1.0"))' <<< "$r" >/dev/null; then pass "a server that still accepts TLS 1.0 and 1.1: found"
else echo "  (this machine's OpenSSL cannot speak TLS 1.0: $(jq -c '[.checks[] | select(.key == "tls.protocols")][0].title' <<< "$r"))"; fi

echo "--- reports"
j=$(ssj shop reports --json); n=$(jq '.reports | length' <<< "$j")
jq -e '.app == "shop" and (.reports | length) >= 12 and (.reports[0].id > .reports[1].id) and (.reports | all(has("grade") and has("summary") and has("profile")))' <<< "$j" >/dev/null && [[ "$(ss shop reports)" == *"REPORT"*"GRADE"* ]] && pass "reports: every scan kept (${n}), the newest first" || fail "reports: $n"
old=$(jq -r '.reports[-1].id' <<< "$j"); jq -e --arg i "$old" '.id == $i and .grade == "F"' <<< "$(ssj shop report "$old" --json)" >/dev/null && pass "report <id>: an old one, as it was" || fail "report by id"
h=$(ss shop report --format=html); [[ "$h" == "<!doctype html>"*"<title>Security scan — shop"*"@media print"*"class=gr"*"Findings"*"Cipi Security Scanner"* ]] && ! grep -q '<script' <<< "$h" && pass "report --format=html: one page, no script, with a print style — the browser makes the PDF" || fail "html: $(head -c 300 <<< "$h")"
m=$(ss shop report --format=md); [[ "$m" == "# Security scan — shop"*"| Grade | **"*"## Findings"*"## Passed"*"## Engines"* ]] && pass "report --format=md" || fail "md: $(head -5 <<< "$m")"
o=$(ss shop report 20200101-000000); o2=$(ss shop report ../../etc/passwd); [[ "$o" == *"No report 20200101-000000"* && "$o2" == *"A report's id looks like"* ]] && pass "a report that is not there, or an id that is a path: refused" || fail "bad report: $o"
j=$(ssj shop --json); jq -e '.app == "shop" and .enabled and .kind == "laravel" and .schedule == "weekly" and (.next | startswith("weekly, ")) and (.cron | test("^[0-9]+ [0-9]+ \\* \\* [0-6]$")) and .last.profile == "pentest" and (.by_status | has("false_positive")) and (.counts | has("critical"))' <<< "$j" >/dev/null \
    && [[ "$(ss shop)" == *"Security Scanner — shop"*"Last scan"*"Open"*"Register"* ]] && pass "status: settings, the next scan, the last one, the open issues" || fail "status: $j"

echo "--- the app's own errors, from its logs"
grep -q '^\*/5 \* \* \* \* root /usr/local/bin/cipi secscan collect-errors' "$S/cron/cipi-secscan" && pass "a cron reads the logs of the apps every five minutes" || fail "errors cron: $(cat "$S/cron/cipi-secscan")"
[[ "$(ss shop errors)" == *"No issue open"* ]] && pass "what the logs held before the scanner was turned on is not an error of today" || fail "old news: $(ss shop errors)"
before=$(ssj shop --json | jq -c '{counts, grade: .last.grade}'); : > "$S/notify.log"
{ for i in 1 2 3; do printf '%s\n' "[2026-12-18 10:0${i}:00] production.ERROR: SQLSTATE[23000]: Integrity constraint violation: 1062 Duplicate entry '48${i}' for key 'orders.PRIMARY' (Connection: mysql, SQL: insert into orders (id) values (48${i})) {\"userId\":${i},\"exception\":\"[object] (Illuminate\\\\Database\\\\UniqueConstraintViolationException(code: 23000): SQLSTATE[23000] at /home/shop/releases/1${i}/app/Orders/Place.php:88)" '[stacktrace]' "#0 /home/shop/releases/1${i}/vendor/x.php(12): y()"; done
  printf '%s\n' '[2026-12-18 10:05:00] production.CRITICAL: Payment gateway unreachable {"exception":"[object] (App\\Exceptions\\GatewayDown(code: 0): Payment gateway unreachable at /home/shop/releases/11/app/Pay.php:17)' \
      '[2026-12-18 10:06:00] production.INFO: Order shipped {"id":5}' '[2026-12-18 10:07:00] production.WARNING: Slow query'; } >> "$LL"
{ echo '2026/12/18 10:08:00 [error] 77#77: *9 FastCGI sent in stderr: "PHP message: PHP Fatal error:  Uncaught Error: Call to undefined function money() in /home/shop/releases/11/app/helpers.php:5" while reading response header from upstream, client: 198.51.100.7, server: shop.test, request: "GET /cart HTTP/2.0", upstream: "fastcgi://unix:/run/php/shop.sock:"'
  echo '2026/12/18 10:09:00 [error] 77#77: *10 connect() failed (111: Connection refused) while connecting to upstream, client: 198.51.100.8, server: shop.test, request: "GET / HTTP/2.0", upstream: "fastcgi://unix:/run/php/shop.sock:"'
  echo '2026/12/18 10:09:30 [error] 77#77: *11 directory index of "/home/shop/current/public/img/" is forbidden, client: 198.51.100.9, server: shop.test'
  echo '2026/12/18 10:09:40 [warn] 77#77: *12 an upstream response is buffered to a temporary file'; } >> "$NE"
ss collect-errors >/dev/null; j=$(ssj shop errors --json)
jq -e '(.issues | length) == 4 and (.issues | all(.category == "errors" and .source == "logs" and .status == "open" and (.code | test("^SHOP-")))) and .errors_open == 4' <<< "$j" >/dev/null \
    && pass "new lines in laravel.log and in nginx's error log: four errors, each an issue — INFO and WARNING lines, a forbidden directory and a buffering notice are not errors" || fail "errors: $(jq -c '[.issues[] | {title, count}]' <<< "$j")"
jq -e '[.issues[] | select(.title | contains("UniqueConstraintViolationException"))][0] | .count == 3 and .seen == 1 and .severity == "medium" and (.evidence | contains("laravel.log, app/Orders/Place.php:88")) and (.evidence | contains("3 time(s)"))' <<< "$j" >/dev/null \
    && pass "the same error three times, with another id and another release each time, is one issue counted three times — with the file and line it came from" || fail "grouping: $(jq -c '[.issues[] | {title: .title[0:60], count, evidence}]' <<< "$j")"
jq -e '([.issues[] | select(.title | contains("GatewayDown"))][0].severity == "high") and ([.issues[] | select(.title | startswith("PHP Fatal error"))][0] | .severity == "high" and (.evidence | contains("nginx-error.log, GET /cart"))) and ([.issues[] | select(.title | startswith("nginx: connect() failed"))] | length == 1)' <<< "$j" >/dev/null \
    && pass "a CRITICAL line and a PHP fatal error (from nginx's log, with the request that hit it) are high; a refused upstream is the 502 it caused" || fail "severities: $(jq -c '[.issues[] | {title: .title[0:50], severity, evidence}]' <<< "$j")"
grep -q '^secscan_error|Error in shop: .* — and 3 more|' "$S/notify.log" && [[ "$(grep -c '^secscan_error' "$S/notify.log")" == 1 ]] && grep -q 'cipi secscan shop errors' "$S/notify.log" && pass "one notification for the four, each with its code" || fail "error notify: $(cut -c1-300 "$S/notify.log")"
[[ "$(ssj shop --json | jq -c '{counts, grade: .last.grade}')" == "$before" ]] && jq -e '.errors_open == 4 and .errors == "on"' <<< "$(ssj shop --json)" >/dev/null && pass "errors are counted apart: the security grade and its open issues do not move" || fail "errors touched the grade"
: > "$S/notify.log"; ss collect-errors >/dev/null; [[ ! -s "$S/notify.log" && "$(ssj shop errors --json | jq '[.issues[].count] | add')" == 6 ]] && pass "nothing new in the logs: nothing counted twice, no notification" || fail "recount"
printf '%s\n' "[2026-12-18 11:00:00] production.ERROR: SQLSTATE[23000]: Integrity constraint violation: 1062 Duplicate entry '999' for key 'orders.PRIMARY' (Connection: mysql, SQL: insert into orders (id) values (999)) {\"exception\":\"[object] (Illuminate\\\\Database\\\\UniqueConstraintViolationException(code: 23000): SQLSTATE[23000] at /home/shop/releases/14/app/Orders/Place.php:88)" >> "$LL"
ss collect-errors >/dev/null; j=$(ssj shop errors --json)
[[ ! -s "$S/notify.log" ]] && jq -e '[.issues[] | select(.title | contains("UniqueConstraintViolationException"))][0] | .count == 4 and .seen == 2' <<< "$j" >/dev/null && pass "an error that is already open happens again: counted, not notified again" || fail "repeat: $(cat "$S/notify.log" | cut -c1-200)"
EC=$(jq -r '[.issues[] | select(.title | contains("GatewayDown"))][0].code' <<< "$j"); ss shop issue "$EC" fixed --note="gateway back" >/dev/null
printf '%s\n' '[2026-12-18 12:00:00] production.CRITICAL: Payment gateway unreachable {"exception":"[object] (App\\Exceptions\\GatewayDown(code: 0): Payment gateway unreachable at /home/shop/releases/15/app/Pay.php:17)' >> "$LL"
ss collect-errors >/dev/null
grep -q "^secscan_error|Error in shop: App.Exceptions.GatewayDown: Payment gateway unreachable|" "$S/notify.log" && jq -e --arg c "$EC" '[.issues[] | select(.code == $c)][0] | .status == "open" and .reopened == 1' <<< "$(ssj shop errors --json)" >/dev/null \
    && pass "an error that was fixed and happens again: open again, and notified" || fail "error reopened: $(cut -c1-200 "$S/notify.log")"
jq '(.issues[] | select(.category == "errors" and (.title | startswith("nginx: connect"))) | .last_seen) = "2026-12-01T00:00:00Z"' "$S/data/shop/issues.json" > "$S/data/shop/i.tmp" && mv "$S/data/shop/i.tmp" "$S/data/shop/issues.json"
ss collect-errors >/dev/null; j=$(ssj shop errors --status=all --json)
jq -e '[.issues[] | select(.title | startswith("nginx: connect"))][0] | .status == "fixed" and (.history[-1].note == "not seen for 7 days")' <<< "$j" >/dev/null && [[ "$(ssj shop --json | jq '.errors_open')" == 3 ]] && pass "an error not seen for a week is fixed by itself" || fail "quiet: $(jq -c '[.issues[] | {t: .title[0:30], status}]' <<< "$j")"
ss shop scan --profile=quick >/dev/null; [[ "$(ssj shop --json | jq '.errors_open')" == 3 ]] && ! jq -e '[.checks[] | select(.category == "errors")] | length > 0' <<< "$(ssj shop report --json)" >/dev/null && pass "a security scan leaves the errors as they are, and they are not in its report" || fail "scan touched errors"
[[ "$(ss shop errors)" == *"CODE"*"TIMES"*"UniqueConstraintViolationException"* && "$(ss shop)" == *"Errors"*"3 open, from its logs"* ]] && pass "errors, and the status, in words" || fail "errors text: $(ss shop errors | head -4)"
printf '%s\n' '2026-12-18T12:00:01Z listening on :3000' 'Error: connect ECONNREFUSED 127.0.0.1:5432' '    at TCPConnectWrap.afterConnect [as oncomplete] (node:net:1595:16)' '{"level":"error","msg":"queue stalled","id":42}' 'panic: runtime error: index out of range [3] with length 3' > "$S/logs/api/app.log.new"
ss api set errors=on >/dev/null; : > "$S/logs/api/app.log"; ss collect-errors api >/dev/null; cat "$S/logs/api/app.log.new" >> "$S/logs/api/app.log"; ss collect-errors >/dev/null; j=$(ssj api errors --json)
jq -e '(.issues | length) == 3 and ([.issues[] | select(.title | startswith("panic:"))][0].severity == "high") and ([.issues[].title] | any(startswith("Error: connect ECONNREFUSED")))' <<< "$j" >/dev/null && pass "a Node, Rust or Go app: its process log — an Error, a JSON line with level error, a panic; not its stack frames, not its ordinary lines" || fail "generic: $(jq -c '[.issues[] | {title, severity}]' <<< "$j")"
j=$(python3 -I - "${LIB}/cipi-secscan.py" <<'PYEOF'
import importlib.util, json, sys
spec = importlib.util.spec_from_file_location("ss", sys.argv[1]); ss = importlib.util.module_from_spec(spec); spec.loader.exec_module(ss)
print(json.dumps({
    "symfony": ss.err_parse("symfony", '[2026-12-18T10:00:00.123456+00:00] request.CRITICAL: Uncaught PHP Exception App\\Exception\\Boom: "It broke" at Kernel.php line 42 {"exception":"[object] (App\\Exception\\Boom(code: 0): It broke at /home/sym/releases/3/src/Kernel.php:42)"} []'),
    "symfony_info": ss.err_parse("symfony", '[2026-12-18T10:00:00.1+00:00] request.INFO: Matched route "home". {"route":"home"} []'),
    "wp": ss.err_parse("php", '[18-Dec-2026 10:00:00 UTC] PHP Fatal error:  Uncaught Error: Call to undefined function foo() in /home/blog/current/wp-content/plugins/x/x.php:3'),
    "wp_notice": ss.err_parse("php", '[18-Dec-2026 10:00:00 UTC] PHP Notice:  Undefined index: a in /home/blog/current/x.php on line 3'),
    "same": ss.err_fingerprint("Duplicate entry '481' for key 'x' at /home/a/releases/11/app/P.php") == ss.err_fingerprint("Duplicate entry '999' for key 'x' at /home/a/releases/14/app/P.php"),
    "different": ss.err_fingerprint("Payment gateway unreachable") != ss.err_fingerprint("Mail server unreachable"),
}))
PYEOF
)
jq -e '(.symfony | .[0] == "high" and (.[1] | contains("Boom")) and .[2] == "src/Kernel.php:42") and .symfony_info == null and (.wp | .[0] == "high" and (.[1] | startswith("Uncaught Error: Call to undefined function foo()")) and (.[2] | endswith("x.php:3"))) and .wp_notice == null and .same and .different' <<< "$j" >/dev/null \
    && pass "Symfony's prod.log and WordPress' debug.log are read the same way (notices are not errors); numbers, quoted values and the release's folder do not make a new error" || fail "formats: $j"
o=$(ss shop set errors=off); ss api set errors=off >/dev/null; ss blog set errors=off >/dev/null; ss spa set errors=off >/dev/null
[[ "$o" == *"errors from its logs: off"* ]] && ! grep -q 'collect-errors' "$S/cron/cipi-secscan" && pass "set errors=off: its logs are not read; with no app left reading, the five-minute cron line goes" || fail "errors off: $o"
echo '[2026-12-18 13:00:00] production.ERROR: Unread {"exception":"[object] (LogicException(code: 0): Unread at /home/shop/releases/1/a.php:1)' >> "$LL"; : > "$S/notify.log"; ss collect-errors >/dev/null
[[ ! -s "$S/notify.log" && "$(ss shop)" == *"its logs are not read (errors=off)"* ]] && pass "…and nothing is collected while it is off" || fail "collected while off"
grep -q '^secscan_error|Monitor|' "${LIB}/notifications.sh" && grep -q 'local urgent=.* secscan_error ' "${LIB}/notifications.sh" && pass "secscan_error is a notification trigger (urgent)" || fail "error trigger"

echo "--- pinned to this server, off, purge"
if unshare -m true 2>/dev/null; then
    printf '127.0.0.1 localhost\n127.0.0.1 shop.test www.shop.test\n' > "$S/hosts"
    o=$(bash "${LIB}/cipi-secscan-net.sh" "$S/hosts" root -- getent hosts www.shop.test 2>&1); out=$(getent hosts www.shop.test 2>&1 || true)
    [[ "$o" == 127.0.0.1*"shop.test"* && -z "$out" ]] && pass "cipi-secscan-net.sh: inside, the app's domains are 127.0.0.1; outside, nothing changed" || fail "net wrapper: in='$o' out='$out'"
    o=$(bash "${LIB}/cipi-secscan-net.sh" "$S/hosts" root -- "$S/bin/nuclei" -u https://shop.test -o "$S/n.jsonl" 2>&1); [[ -s "$S/n.jsonl" ]] && pass "an engine run through it writes its report" || fail "net wrapper engine: $o"
else
    echo "  (no mount namespaces here: the wrapper that pins the engines is not run)"
fi
o=$(bash "${LIB}/cipi-secscan-net.sh" /nonexistent root -- true 2>&1); [[ "$o" == *"usage:"* ]] && pass "the wrapper without its hosts file: refuses to run the engine" || fail "wrapper usage: $o"
fn _ss_workdir shop >/dev/null; grep -q '^127\.0\.0\.1 shop\.test www\.shop\.test' "$S/data/.work/shop/hosts" && [[ "$(stat -c %a "$S/data/.work/shop/out")" == 700 ]] && pass "the hosts file of a scan names the app's domain and its aliases" || fail "hosts: $(cat "$S/data/.work/shop/hosts" 2>&1)"
j=$(fn _ss_context shop standard manual "$S/data/.work/shop"); jq -e '.connect == "127.0.0.1" and .domain == "shop.test" and .kind == "laravel" and .ssl and (.release | endswith("/home/shop/current")) and (.webroot | endswith("/current/public")) and (.env_file | endswith("/shared/.env")) and .as_app == [] and .posture.waf == "block"' <<< "$j" >/dev/null \
    && pass "what the scanner is told of an app comes from Cipi's own records: there is nowhere to name another target" || fail "context: $j"
j=$(SECSCAN_RUNAS=users bash -c "source '$S/h.sh' 2>/dev/null; _ss_context shop standard manual /w" 2>/dev/null || true)
jq -e '.as_app == ["runuser", "-u", "shop", "--"] and .as_scan == ["runuser", "-u", "cipi-secscan", "--"] and (.as_net | .[0] | endswith("cipi-secscan-net.sh")) and .as_net[1] == "/w/hosts" and .as_net[2] == "cipi-secscan"' <<< "$j" >/dev/null \
    && pass "on a server: the code is read as the app's own user, the network engines run as cipi-secscan through the wrapper" || echo "  (SECSCAN_RUNAS is fixed for this run: the per-user commands are read from the source instead)"
grep -q 'as_app=$(jq -cn --arg u "$app" .\["runuser", "-u", $u, "--"\].)' "${LIB}/secscan.sh" && grep -q 'as_net=$(jq -cn --arg w "$SECSCAN_NET"' "${LIB}/secscan.sh" && pass "(source) the engines never run as root" || fail "runas source"
printf 'abcDEF0123456789abcDEF0123456789abcdef01\n' | bash -c "$H secscan_command wpscan-token" >/dev/null 2>&1; [[ "$(stat -c %a "$S/data/.home/.wpscan/scan.yml")" == 600 ]] && grep -q 'api_token: "abcDEF' "$S/data/.home/.wpscan/scan.yml" && jq -e '.wpscan_token' <<< "$(ssj tools --json)" >/dev/null \
    && pass "wpscan-token: read from standard input, kept in a file of the scanner's user" || fail "wpscan token"
o=$(printf 'not a token!\n' | bash -c "$H secscan_command wpscan-token" 2>&1); [[ "$o" == *"not a WPScan API token"* ]] && ss wpscan-token --clear >/dev/null && [[ ! -f "$S/data/.home/.wpscan/scan.yml" ]] && pass "what is not a token is refused; --clear removes it" || fail "token bad: $o"
j=$(ssj tools --json); jq -e '([.engines[] | select(.id == "zap")][0] | .installed and .package == "sec-zap" and .profile == "pentest") and ([.engines[] | select(.id == "wpscan")][0].only == "wordpress") and .nuclei_templates' <<< "$j" >/dev/null && [[ "$(ss tools)" == *"trivy"*"installed"*"sec-trivy"* ]] && pass "tools: each engine, installed or not, its package, its profile" || fail "tools: $j"
o=$(ss shop off); [[ "$o" == *"no more scans. Its reports and issues stay"* ]] && ! grep -q 'secscan shop scan' "$S/cron/cipi-secscan" && [[ -f "$S/data/shop/issues.json" ]] && [[ "$(ss shop scan)" == *"is off for 'shop'"* ]] && [[ "$(ss shop issues)" == *"SHOP-"* ]] \
    && pass "off: no more scans, its cron line goes — reports and issues can still be read" || fail "off: $o"
o=$(ss shop off --purge); [[ "$o" == *"are deleted"* && ! -d "$S/data/shop" ]] && pass "off --purge: its reports and issues are deleted" || fail "purge: $o"
fn secscan_remove_app blog >/dev/null; ss blog off >/dev/null; ss api off >/dev/null; ss spa off >/dev/null
[[ ! -d "$S/data/blog" && ! -f "$S/cron/cipi-secscan" ]] && grep -q 'secscan_remove_app "\$app"' "${LIB}/app.sh" && pass "an app that is deleted takes its reports with it; with no app left on, the cron file goes" || fail "remove app"

echo "--- the command, the panel, the help"
grep -q 'secscan)    _maybe_cmd_help secscan' "${ROOT}/cipi" && pass "cipi secscan is a command" || fail "dispatcher"
grep -q '/usr/local/bin/cipi secscan \*, ' "${LIB}/cipi-api-sudoers.sh" && pass "the panel may run it" || fail "sudoers"
grep -q '_help_cmd "cipi secscan <app> scan"' "${ROOT}/cipi" && grep -q '        secscan)' "${LIB}/completion.sh" && pass "help and completion" || fail "help"
grep -q 'cipi-secscan.py' "${LIB}/self-update.sh" && grep -q 'cipi-secscan.py' "${ROOT}/setup.sh" && pass "cipi-secscan.py is installed with the other helpers" || fail "helper"
! grep -rqi 'boogle' "${LIB}/secscan.sh" "${LIB}/cipi-secscan.py" "${LIB}/cipi-secscan-net.sh" && pass "its name is Security Scanner, everywhere" || fail "old name"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
