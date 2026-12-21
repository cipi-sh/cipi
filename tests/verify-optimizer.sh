#!/bin/bash
# Cipi 6.0.0 — Optimizer: change what an app answers, without touching the app.
#   cipi optimizer <app> init|check|apply|on|off|show|preview|versions|rollback|tm|missing|images, cipi optimizer engine
# The rules are a JSON file in the app's home; cipi-optimizer.py checks and
# compiles them; nginx loads the result with its configuration, and its
# JavaScript module (lib/optimizer/engine.js) rewrites the pages. Redirects
# and image formats are nginx's own.
#
# systemctl, apt-get, cwebp and the app's user are stubs; optimizer.sh,
# cipi-optimizer.py, engine.js and common.sh are real, and every command runs
# under set -euo pipefail. With an nginx that has the JavaScript module, it is
# a real one: pages are files and a PHP backend behind a proxy, and every
# request below goes through the engine.
# Run from repo root: bash tests/verify-optimizer.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
S="${TMP}/s"
cleanup() { [[ -f "$S/nginx.pid" ]] && kill "$(cat "$S/nginx.pid")" 2>/dev/null; [[ -f "$S/php.pid" ]] && kill "$(cat "$S/php.pid")" 2>/dev/null; rm -rf "${TMP:?}"; }
trap cleanup EXIT
echo "=== Optimizer: change what an app answers ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "  (python3 not installed)"; exit 1; }
REAL_NGINX=$(command -v nginx 2>/dev/null || true); REAL_CURL=$(command -v curl 2>/dev/null || true); REAL_PHP=$(command -v php 2>/dev/null || true)
NJS=""; for f in /usr/lib/nginx/modules/ngx_http_js_module.so /usr/lib64/nginx/modules/ngx_http_js_module.so /etc/nginx/modules/ngx_http_js_module.so; do [[ -f "$f" ]] && NJS="$f"; done
for f in optimizer.sh app.sh common.sh completion.sh cipi-api-sudoers.sh self-update.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"
python3 -m py_compile "${LIB}/cipi-optimizer.py" 2>/dev/null && pass "cipi-optimizer.py compiles" || fail "cipi-optimizer.py"
rm -rf "${LIB}/__pycache__/cipi-optimizer"*.pyc 2>/dev/null
[[ -f "${LIB}/optimizer/engine.js" ]] && pass "the engine is there" || fail "engine.js missing"

echo "--- the rules, checked and compiled"
PY="${LIB}/cipi-optimizer.py"
comp() { jq -n -c --argjson s "$1" --argjson tm "${2:-{\}}" --arg css "${3:-}" --argjson e "${4:-true}" '{source: $s, key: "k", tm: $tm, critical: $css, engine: $e}' | python3 -I "$PY" compile shop 2>&1; }
c=$(comp '{"rules":[{"id":"a","match":"/blog/*","set":{"title":"{h1} | Shop","meta.description":"x","og:title":"y","twitter:card":"summary","html.lang":"it","header.X-A":"1"}},{"select":"main > a.cta, footer a[href^=\"/buy\"]:not(.x)","text":"Buy","add_class":"btn  big"},{"id":"g","match":["/a/*","/b"],"not":"/a/skip","rules":[{"id":"g1","canonical":"senza-query"},{"id":"g2","match":"/a/deep/*","replace":[{"text":"Old","with":"New"},{"text":"x","with":"y","case":false}]}]}]}')
jq -e '.summary.rules == 4 and .needs_engine and ([.compiled.rules[].id] == ["a","r2","g1","g2"])
       and (.compiled.rules[0] | .m == [["/blog/*"]] and .h == [["X-A","1"]] and ([.ops[].k] == ["title","meta","prop","meta","lang"]))
       and (.compiled.rules[1].ops[0] | .addc == ["btn","big"] and .text == "Buy" and (.s | length) == 2 and .s[0] == [[">",{"t":"a","c":["cta"]}],[" ",{"t":"main"}]] and .s[1][0][1] == {"t":"a","a":[["href","^","/buy"]],"n":[{"c":["x"]}]})
       and (.compiled.rules[2] | .m == [["/a/*","/b"]] and .x == [["/a/skip"]] and .ops == [{"k":"canonical","mode":"noquery"}])
       and (.compiled.rules[3] | .m == [["/a/*","/b"],["/a/deep/*"]] and .ops[1] == {"k":"replace","a":"x","b":"y","ci":true})
       and .source.rules[2].rules[0].canonical == "no-query" and .source.rules[1].id == "r2"' <<< "$c" >/dev/null \
    && pass "rules, rules inside rules (the address narrows), selectors parsed, a name for a rule that has none, the source written one way" || fail "compile: $(jq -c '.compiled.rules' <<< "$c" 2>&1 | head -c 600)"
c=$(comp '{"redirects":[{"from":"/old","to":"/new"},{"from":"/docs/*","to":"https://docs.example.com/*","status":308},{"from":"/q","to":"/search?x=1","status":302}]}' '{}' '' false)
jq -e '.needs_engine == false and .summary.redirects == 3 and (.http | contains("\"/old\" \"/new$is_args$args\";") and contains("\"~^/docs/(?<cipi_opt_rest>.*)$\" \"https://docs.example.com/$cipi_opt_rest$is_args$args\";") and contains("\"/q\" \"/search?x=1\";") and (contains("js_preload_object") | not))
       and (.rewrite | contains("if ($cipi_opt_shop_r301) { return 301 $cipi_opt_shop_r301; }") and contains("return 308") and contains("return 302"))' <<< "$c" >/dev/null \
    && pass "redirects are nginx's own (maps by status), keep the visitor's query, and need no engine" || fail "redirects: $(jq -r '.http' <<< "$c" 2>&1 | head -12)"
c=$(comp '{"translations":{"source":"it","languages":["en","pt-br"],"skip":["/api/*"],"collect":true},"performance":{"lazy_images":true,"eager_images":2,"defer_scripts":true,"defer_keep":["jquery"],"preconnect":true,"critical_css":"resources/critical.css","images":["webp","avif"]}}' '{"en":{"Ciao   mondo":"Hello world","":"x","k":""},"de":{"a":"b"}}' 'body{margin:0}</STYLE><script>')
jq -e '.compiled.i18n == {"source":"it","langs":["en","pt-br"],"tm":{"en":{"Ciao mondo":"Hello world"},"pt-br":{}},"alternates":true,"collect":true,"skip":["/api/*"]}
       and .compiled.perf == {"lazy":true,"eager":2,"defer":true,"keep":["jquery"],"preconnect":true,"critical":"body{margin:0}<\\/STYLE><script>","css":true}
       and (.rewrite | contains("rewrite \"^/(?:en|pt\\-br)/?(.*)$\" /$1 last;")) and (.http | contains("map $request_uri $cipi_opt_shop_lang") and contains("map $request_uri $cipi_opt_shop_path"))
       and (.server | contains("try_files $cipi_opt_img$cipi_opt_avif $cipi_opt_img$cipi_opt_webp $uri =404;") and contains("add_header Vary"))
       and .summary.translations == {"en":1,"pt-br":0} and .summary.i18n' <<< "$c" >/dev/null \
    && pass "translations (a memory per language, its keys with one space), performance, the images' location — a </style> in the critical CSS cannot close its tag" || fail "i18n/perf: $(jq -c '{i: .compiled.i18n, p: .compiled.perf, r: .rewrite}' <<< "$c" 2>&1 | head -c 700)"
n=0
while IFS='|' read -r src want; do
    [[ -n "$src" ]] || continue
    n=$((n + 1)); o=$(comp "$src"); [[ "$o" == *"$want"* ]] || fail "should be refused (${want}): ${src} → ${o}"
done <<'BAD'
{"rules":[{"match":"blog"}]}|is not a path
{"rules":[{"match":"/a b"}]}|is not a path
{"rules":[{"match":"/a/(.*)","set":{"title":"x"}}]}|is not a path
{"rules":[{"id":"A b","set":{"title":"x"}}]}|an id is
{"rules":[{"id":"a","set":{"title":"x"}},{"id":"a","set":{"title":"y"}}]}|two rules are called
{"rules":[{"id":"a"}]}|does nothing
{"rules":[{"set":{"body":"x"}}]}|not something a page's head has
{"rules":[{"set":{"title":""}}]}|is empty
{"rules":[{"canonical":"ftp://x"}]}|no-query, self, none
{"rules":[{"headers":{"Set-Cookie":"a=b"}}]}|not a header a rule may set
{"rules":[{"headers":{"X-A":"a\nb"}}]}|line break
{"rules":[{"headers":{"X A":"b"}}]}|not a header a rule may set
{"rules":[{"select":"div"}]}|say what to do with them
{"rules":[{"attr":{"a":"b"}}]}|needs a select
{"rules":[{"select":"div::before","text":"x"}]}|is not understood
{"rules":[{"select":"div + p","text":"x"}]}|is not understood
{"rules":[{"select":"a:not(:not(b))","text":"x"}]}|is not understood
{"rules":[{"select":"div","text":"a","html":"b"}]}|text or html
{"rules":[{"select":"div","remove":true,"text":"a"}]}|nothing else can be done
{"rules":[{"select":"div","attr":{"on click":"x"}}]}|not an attribute's name
{"rules":[{"select":"div","add_class":"a;b"}]}|class names
{"rules":[{"replace":{"with":"x"}}]}|replace is
{"rules":[{"replace":{"text":"","with":"x"}}]}|is empty
{"rules":[{"nope":1,"set":{"title":"x"}}]}|is not a part of a rule
{"nope":[]}|is not a part of the rules
{"rules":{}}|rules is a list
{"redirects":[{"from":"/a","to":"/a"}]}|to itself
{"redirects":[{"from":"/a","to":"/b"},{"from":"/a","to":"/c"}]}|redirected twice
{"redirects":[{"from":"/a*b","to":"/c"}]}|from is a path
{"redirects":[{"from":"/a","to":"/b; rm"}]}|to is a path or an address
{"redirects":[{"from":"/a","to":"/$uri"}]}|to is a path or an address
{"redirects":[{"from":"/a","to":"javascript:alert(1)"}]}|to is a path or an address
{"redirects":[{"from":"/a","to":"/b","status":200}]}|status is 301
{"redirects":[{"from":"/a","to":"/b/*"}]}|stands for what the * of from matched
{"translations":{"source":"it","languages":["it"]}}|is the language the site is written in
{"translations":{"source":"it","languages":["EN"]}}|a list of languages
{"translations":{"source":"it","languages":[]}}|a list of languages
{"performance":{"nope":true}}|is not one of
{"performance":{"lazy_images":true,"eager_images":99}}|0 to 20
{"performance":{"images":["gif"]}}|webp, avif, or both
{"performance":{"critical_css":"../../etc/passwd"}}|is a file of the app
{"performance":{"critical_css":"missing.css"}}|was not found
BAD
pass "refused, each with its reason: ${n} sets of rules — paths that are patterns, selectors it does not know, headers it may not set, redirects that could write nginx's text"
o=$(comp '{"rules":[{"set":{"title":"x"}}]}' '{}' '' false); [[ "$o" == *"they need the engine"*"cipi optimizer engine install"* ]] && pass "rules that change pages, with no engine: refused, and said how to get it" || fail "no engine: $o"
big=$(python3 -c 'import json; print(json.dumps({"rules":[{"id":"r%d" % i, "match":"/p%d" % i, "set":{"title":"t"}} for i in range(301)]}))'); o=$(comp "$big"); [[ "$o" == *"300 rules at most"* ]] && pass "301 rules: refused" || fail "too many: ${o:0:200}"
deep='{"rules":[{"rules":[{"rules":[{"rules":[{"rules":[{"rules":[{"rules":[{"set":{"title":"x"}}]}]}]}]}]}]}]}'; o=$(comp "$deep"); [[ "$o" == *"6 levels at most"* ]] && pass "rules seven levels deep: refused" || fail "deep: $o"

# ── a server in a folder ─────────────────────────────────────────
mkdir -p "$S/bin" "$S/cfg" "$S/log" "$S/etc/conf.d" "$S/etc/sites" "$S/etc/cipi-optimizer" "$S/home/shop/current" "$S/www/shop/blog" "$S/www/shop/img" "$S/php"
printf '%s\n' '#!/bin/bash' "echo \"systemctl \$*\" >> '$S/calls.log'" 'if [[ "$1 $2" == "reload nginx" ]]; then' "    [[ -f '$S/reload-fails' ]] && exit 1" \
    "    [[ -f '$S/nginx.pid' ]] && { bash '$S/bin/shadow'; kill -HUP \"\$(cat '$S/nginx.pid')\" 2>/dev/null; sleep 0.5; }" '    exit 0' 'fi' 'exit 0' > "$S/bin/systemctl"
printf '%s\n' '#!/bin/bash' "echo \"apt-get \$*\" >> '$S/calls.log'" 'exit 0' > "$S/bin/apt-get"
printf '%s\n' '#!/bin/bash' "rm -rf '$S/shadow'; cp -r '$S/etc' '$S/shadow'" "sed -i 's#$S/etc/#$S/shadow/#g' '$S/shadow/nginx.conf'" \
    "for f in '$S'/shadow/sites/*; do [[ -f \"\$f\" ]] || continue; sed -i -E -e '/^    listen \\[::\\]:/d' -e 's/^    listen 80;\$/    listen 127.0.0.1:18810;/' \"\$f\"; done" > "$S/bin/shadow"
LIVE=false
if [[ -n "$REAL_NGINX" && -n "$NJS" && -n "$REAL_CURL" ]]; then
    printf '%s\n' '#!/bin/bash' "echo \"nginx \$*\" >> '$S/calls.log'" "[[ -f '$S/refuse' ]] && { echo 'nginx: [emerg] refused by the test' >&2; exit 1; }" "bash '$S/bin/shadow'" \
        "exec '$REAL_NGINX' -e '$S/log/error.log' -c '$S/shadow/nginx.conf' \"\$@\"" > "$S/bin/nginx"
    LIVE=true
else
    printf '%s\n' '#!/bin/bash' "echo \"nginx \$*\" >> '$S/calls.log'" "[[ -f '$S/refuse' ]] && { echo 'nginx: [emerg] refused by the test' >&2; exit 1; }" 'exit 0' > "$S/bin/nginx"
    echo "  (no nginx with its JavaScript module here: what is written is not given to nginx, and no page is asked)"
fi
chmod +x "$S/bin/systemctl" "$S/bin/apt-get" "$S/bin/shadow" "$S/bin/nginx"
{
    [[ -n "$NJS" ]] && echo "load_module ${NJS};"
    printf '%s\n' "user $(id -un);" "worker_processes 2;" "pid $S/nginx.pid;" "error_log $S/log/error.log info;" "events { worker_connections 256; }" "http {" "    access_log off;" \
        "    client_body_temp_path $S/t1; proxy_temp_path $S/t2; fastcgi_temp_path $S/t3; uwsgi_temp_path $S/t4; scgi_temp_path $S/t5;" \
        "    types { text/html html; text/plain txt; image/png png; image/jpeg jpg; image/webp webp; image/avif avif; application/javascript js; text/css css; }" \
        "    gzip on; gzip_min_length 200; gzip_types text/plain application/json;" "    include $S/etc/conf.d/*.conf;" "    include $S/etc/sites/*;" "}"
} > "$S/etc/nginx.conf"
echo '{"shop":{"php":"8.5","domain":"shop.test"},"blog":{"php":"8.5","domain":"blog.test"}}' > "$S/cfg/apps.json"
# The app: files, and pages that a PHP backend makes behind a proxy.
printf '%s\n' '<!DOCTYPE html>' '<html lang="it">' '<head>' '<meta charset="utf-8">' '<title>Post</title>' '<meta name="description" content="old description">' \
    '<link rel="canonical" href="http://wrong.example/x">' '<link rel="stylesheet" href="/app.css">' '<link rel="stylesheet" href="https://cdn.example.net/x.css">' \
    '<script src="/jquery.js"></script>' '<script src="https://stats.example.org/a.js"></script>' '<script>var s = "<img src=x> Old Name in a script";</script>' \
    '<style>.a > .b { color: red } /* Old Name */</style>' '</head>' '<body>' '<!-- Old Name in a comment -->' '<nav><a href="/">Home</a> <a href="/blog/post.html?x=1&amp;y=2">Post</a> <a href="/img/a.png">file</a> <a href="https://other.example/">out</a> <a href="/api/x">api</a></nav>' \
    '<main>' '<h1>Ciao <em>mondo</em></h1>' '<p>Benvenuti da Old Name, il negozio.' '<p>Secondo paragrafo &amp; altro' '<img src="/img/a.png" alt="Una sedia">' '<img src="/img/b.png" loading="eager">' '<img src="/img/c.png">' \
    '<a class="cta big" href="/buy?x=1&amp;y=2">Compra</a>' '<div id="ad"><p>ad <b>here</b></p></div>' '<ul><li>uno<li>due</ul>' '<form action="/search"><input type="submit" value="Cerca"><input placeholder="Cerca qui"></form>' \
    '<span translate="no">Benvenuti</span>' '<textarea>Old Name stays</textarea>' '</main>' '<footer><a href="/buy/now">Compra</a></footer>' '</body>' '</html>' > "$S/www/shop/blog/post.html"
cp "$S/www/shop/blog/post.html" "$S/www/shop/index.html"
head -c 5000 /dev/urandom > "$S/www/shop/img/a.png"; printf 'WEBP-of-a' > "$S/www/shop/img/a.png.webp"; printf 'AVIF-of-a' > "$S/www/shop/img/a.png.avif"; head -c 3000 /dev/urandom > "$S/www/shop/img/b.png"; printf 'WEBP-of-b' > "$S/www/shop/img/b.png.webp"
printf 'plain Old Name\n' > "$S/www/shop/a.txt"
printf '<html><head><title>L</title></head><body>caf\xe9 Old Name</body></html>' > "$S/www/shop/latin.html"
python3 -c "
import sys
open(sys.argv[1], 'w').write('<html><head><title>Big</title></head><body>' + ('<p>Old Name row</p>\n' * 200000) + '</body></html>')" "$S/www/shop/big.html"
printf '%s\n' '<?php' '$u = parse_url($_SERVER["REQUEST_URI"], PHP_URL_PATH);' \
    'if ($u === "/app/redirect") { header("Location: /app/hello?from=redirect", true, 302); exit; }' \
    'if ($u === "/app/json") { header("Content-Type: application/json"); echo json_encode(["name" => "Old Name", "pad" => str_repeat("x", 400)]); exit; }' \
    'if ($u === "/app/latin") { header("Content-Type: text/html; charset=iso-8859-1"); echo "<html><head><title>L</title></head><body>Old Name</body></html>"; exit; }' \
    'if ($u === "/app/missing") { http_response_code(404); echo "<html><head><title>Nope</title></head><body>Old Name</body></html>"; exit; }' \
    'header("Content-Type: text/html; charset=UTF-8");' \
    'echo "<html><head><title>App</title></head><body><h1>Dynamic</h1><p>Old Name asked for " . htmlspecialchars($_SERVER["REQUEST_URI"]) . "</p>";' \
    'for ($i = 0; $i < 300; $i++) { echo "<p>row $i</p>\n"; if ($i % 50 === 0) { flush(); } }' 'echo "<p>Benvenuti</p></body></html>";' > "$S/php/index.php"
if [[ "$LIVE" == true && -n "$REAL_PHP" ]]; then ( cd "$S/php" && exec "$REAL_PHP" -S 127.0.0.1:18812 index.php >/dev/null 2>&1 ) & echo $! > "$S/php.pid"; fi
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' PATH=\"$S/bin:\$PATH\"" \
    "export OPT_DIR='$S/cfg/optimizer' OPT_NGX_DIR='$S/etc/cipi-optimizer' OPT_NGX_CONF='$S/etc/conf.d/cipi-optimizer.conf' OPT_NGX_MAIN=\"\${OPT_NGX_MAIN:-$S/etc/nginx.conf}\" OPT_HOME_ROOT='$S/home' OPT_SITES='$S/etc/sites' OPT_PREVIEW_BASE='http://127.0.0.1:18810'" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" "vault_write() { cat > '$S/cfg/'\"\$1\".w && mv -f '$S/cfg/'\"\$1\".w '$S/cfg/'\"\$1\"; }" \
    "app_exists() { jq -e --arg a \"\$1\" 'has(\$a)' '$S/cfg/apps.json' >/dev/null 2>&1; }" \
    "app_get() { jq -r --arg a \"\$1\" --arg k \"\$2\" '.[\$a][\$k] // empty' '$S/cfg/apps.json'; }" \
    '# The app'"'"'s own user, here: this one.' 'app_read() { cat -- "$2" 2>/dev/null; }' 'app_write() { mkdir -p "$(dirname "$2")"; cat > "$2"; }' 'app_as() { shift; "$@"; }' 'app_has_tls() { return 1; }' \
    "log_action() { echo \"\$*\" >> '$S/actions.log'; }" \
    "source '${LIB}/optimizer.sh'" \
    '# A vhost as an app has it — files, a proxy, the ACME path — written again at every change, then given to the Optimizer as lib/app.sh does.' \
    '_create_nginx_vhost() {' \
    "    printf '%s\\n' 'server {' '    listen 80;' '    listen [::]:80;' \"    server_name \$2;\" \"    root $S/www/\$1;\" '    index index.html;' \\" \
    "        '    location ^~ /.well-known/acme-challenge/ {' '        default_type \"text/plain\";' '        try_files \$uri =404;' '    }' \\" \
    "        '    location /app/ {' '        proxy_pass http://127.0.0.1:18812;' '        proxy_set_header Host \$host;' '    }' \\" \
    "        '    location / {' '        try_files \$uri \$uri/ =404;' '    }' '}' > '$S/etc/sites/'\"\$1\"" \
    '    if vault_read apps.json | jq -e --arg a "$1" ".[\$a].optimizer.enabled == true" >/dev/null 2>&1; then optimizer_vhost_finish "$1"; fi' \
    '}' \
    '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
H="source '$S/h.sh';"
op() { bash -c "$H optimizer_command \"\$@\"" _ "$@" 2>&1 < /dev/null; }
opj() { bash -c "$H optimizer_command \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }
fn() { bash -c "$H \"\$@\"" _ "$@" 2>&1 < /dev/null; }
bash -c "$H _create_nginx_vhost shop shop.test 8.5; _create_nginx_vhost blog blog.test 8.5"
mkdir -p "$S/www/blog"; echo '<html><head><title>Blog</title></head><body>Old Name</body></html>' > "$S/www/blog/index.html"
cp "$S/etc/sites/shop" "$S/shop.vhost.before"
if [[ "$LIVE" == true ]]; then "$S/bin/nginx" >/dev/null 2>&1; sleep 0.6; [[ -f "$S/nginx.pid" ]] || { LIVE=false; fail "nginx did not start: $(tail -3 "$S/log/error.log")"; }; fi
live() { [[ "$LIVE" == true ]]; }
RC=("${REAL_CURL:-curl}" --noproxy '*' -s --max-time 10)
get() { "${RC[@]}" -H "Host: shop.test" "$@"; }
page() { get "http://127.0.0.1:18810$1"; }
SRC="$S/home/shop/optimizer.json"

echo "--- the engine, init, check"
jq -e '.installed == true' <<< "$(opj engine --json)" >/dev/null && pass "engine status --json: installed (a load_module line names nginx's JavaScript module)" || { [[ -z "$NJS" ]] && pass "engine status --json: not installed here" || fail "engine status: $(opj engine --json)"; }
o=$(OPT_NGX_MAIN="$S/none.conf" op engine); [[ "$o" == *"not installed"*"cipi optimizer engine install"* ]] && pass "engine status without it: says what works without it and how to install it" || fail "engine text: $o"
o=$(op nope); [[ "$o" == *"App 'nope' not found"* ]] && pass "an app that is not there: said" || fail "nope: $o"
o=$(op shop); [[ "$o" == *"off — cipi optimizer shop on"*"not there yet: cipi optimizer shop init"* ]] && pass "status of an app that never had it: off, no rules file yet" || fail "status: $o"
o=$(op shop check); [[ "$o" == *"No rules in"*"cipi optimizer shop init"* ]] && pass "check with no file: says how to get one" || fail "check none: $o"
o=$(op shop init); [[ "$o" == *"written"* && -f "$SRC" ]] && jq -e '.rules | length == 2' "$SRC" >/dev/null && pass "init: a first optimizer.json in the app's home, two rules to start from" || fail "init: $o"
o=$(op shop init); [[ "$o" == *"already there"* ]] && pass "init twice: the file is left alone" || fail "init twice: $o"
o=$(op shop check); [[ "$o" == *"well written: 2 rule(s) · performance: preconnect"* ]] && pass "check: what the rules would do, nothing changed" || fail "check: $o"
[[ ! -e "$S/etc/cipi-optimizer/shop.server.conf" && ! -e "$S/cfg/optimizer" ]] && cmp -s "$S/etc/sites/shop" "$S/shop.vhost.before" && pass "check writes nothing" || fail "check wrote"
echo '{"rules": [' > "$SRC"; o=$(op shop check); [[ "$o" == *"is not JSON"* ]] && pass "a file that is not JSON: said" || fail "bad json: $o"
echo '{"rules":[{"select":"div"}]}' > "$SRC"; o=$(op shop apply); [[ "$o" == *"say what to do with them"* && ! -e "$S/etc/cipi-optimizer/shop.server.conf" ]] && pass "apply of rules that are refused: the reason, nothing changed" || fail "apply bad: $o"

echo "--- apply: pages"
cat > "$SRC" <<'RULES'
{
  "rules": [
    {"id": "titoli", "match": "/blog/*", "set": {"title": "{h1} | Shop", "meta.description": "Leggi {h1} su {host}", "og:title": "{h1}", "meta.robots": "index,follow"}},
    {"id": "canonical", "match": "/*", "canonical": "senza-query", "headers": {"X-Robots-Tag": "all"}},
    {"id": "immagini", "select": "img:not([loading])", "attr": {"loading": "lazy", "decoding": "async"}},
    {"id": "rebrand", "replace": {"text": "Old Name", "with": "New & Co"}},
    {"id": "blog", "match": "/blog/*", "not": "/blog/skip.html", "rules": [
      {"id": "cta", "select": "main a.cta, footer > a[href^=\"/buy\"]", "text": "Buy <now>", "add_class": "btn", "attr": {"data-x": "a\"b", "href": null}},
      {"id": "ad", "select": "#ad", "remove": true},
      {"id": "h1", "select": "h1", "after": "<p class=\"sub\">sotto il titolo</p>", "prepend": "» "},
      {"id": "ul", "select": "ul", "append": "<li>tre</li>", "before": "<h2>Lista</h2>"},
      {"id": "off", "enabled": false, "select": "nav", "remove": true},
      {"id": "ld", "head": "<script type=\"application/ld+json\">{\"@type\":\"Article\",\"headline\":\"{h1}\"}</script>"}
    ]}
  ],
  "redirects": [{"from": "/vecchia", "to": "/blog/post.html"}, {"from": "/old-blog/*", "to": "/blog/*", "status": 302}]
}
RULES
cp "$S/www/shop/blog/post.html" "$S/www/shop/blog/skip.html"
: > "$S/calls.log"; o=$(op shop apply)
[[ "$o" == *"Optimizer of 'shop': 9 rule(s) · 2 redirect(s)"* ]] && pass "apply: on, and what it does" || fail "apply: $o"
v=$(cat "$S/etc/sites/shop")
grep -qx "    include $S/etc/cipi-optimizer/shop.server.conf;" <<< "$v" && [[ "$(grep -n 'shop.server.conf' <<< "$v" | cut -d: -f1)" == $(( $(grep -n '    server_name ' <<< "$v" | cut -d: -f1) + 1 )) ]] \
    && [[ "$(tail -n 2 <<< "$v" | head -n 1)" == "    include $S/etc/cipi-optimizer/shop.rewrite.conf;" ]] && pass "the vhost: who the app is right after its names, its redirects at the very end of the server" || fail "vhost includes: $v"
[[ "$(grep -c 'js_header_filter cipi_opt.header;' <<< "$v")" == 2 && "$(grep -c 'js_body_filter cipi_opt.body buffer_type=buffer;' <<< "$v")" == 2 ]] && ! sed -n '/acme-challenge/,/    }/p' <<< "$v" | grep -q js_ \
    && grep -A1 'proxy_pass http://127.0.0.1:18812;' <<< "$v" | grep -q 'js_header_filter' && pass "the engine is in the two locations that answer (the proxy, the files) — not in the ACME one" || fail "vhost filters: $v"
grep -q "^js_import cipi_opt from ${LIB}/optimizer/engine.js;$" "$S/etc/conf.d/cipi-optimizer.conf" && grep -q "^js_preload_object cipi_opt_shop from $S/cfg/optimizer/shop.json;$" "$S/etc/cipi-optimizer/shop.http.conf" \
    && [[ "$(stat -c %a "$S/cfg/optimizer/shop.json")" == 600 && "$(stat -c %a "$S/cfg/optimizer")" == 700 ]] && pass "nginx imports the engine once and preloads the app's compiled rules — a file of root's alone" || fail "http conf"
jq -e '.shop.optimizer | .enabled and .version == 1 and (.key | length) == 48 and .summary.rules == 9 and (.applied_at | test("^20"))' "$S/cfg/apps.json" >/dev/null && grep -q 'OPTIMIZER: shop applied' "$S/actions.log" && grep -q 'systemctl reload nginx' "$S/calls.log" \
    && pass "kept on the app (apps.json), with a key of its own; logged; nginx reloaded" || fail "state: $(jq -c '.shop.optimizer' "$S/cfg/apps.json")"
j=$(opj shop --json); jq -e '.enabled and .engine and .version == 1 and .has_file and (.source.rules | length) == 5 and (has("key") | not) and .summary.redirects == 2' <<< "$j" >/dev/null && pass "status --json: on, the rules, the summary — never the key" || fail "status json: $j"
if live; then
    p=$(page "/blog/post.html?utm_source=x")
    grep -q '<title>Ciao mondo | Shop</title>' <<< "$p" && grep -q '<meta name="description" content="Leggi Ciao mondo su shop.test">' <<< "$p" && grep -q '<meta property="og:title" content="Ciao mondo">' <<< "$p" && grep -q '<meta name="robots" content="index,follow">' <<< "$p" \
        && pass "the head: a title made from the page's own h1, the description changed in place, og:title and robots added" || fail "head: $(sed -n '1,20p' <<< "$p")"
    [[ "$(grep -c 'rel="canonical"' <<< "$p")" == 1 ]] && grep -q '<link rel="canonical" href="http://shop.test/blog/post.html">' <<< "$p" && pass "canonical: the address without its query — the wrong one the app wrote is replaced, not doubled" || fail "canonical: $(grep canonical <<< "$p")"
    grep -q '<script type="application/ld+json">{"@type":"Article","headline":"Ciao mondo"}</script></head>' <<< "$p" && pass "head: structured data added before </head>" || fail "ld: $(grep ld+json <<< "$p")"
    grep -q '<img src="/img/a.png" alt="Una sedia" loading="lazy" decoding="async">' <<< "$p" && grep -q '<img src="/img/b.png" loading="eager">' <<< "$p" && grep -q '<img src="/img/c.png" loading="lazy" decoding="async">' <<< "$p" \
        && pass "select img:not([loading]): the two images without it get loading and decoding; the one that has it is left byte for byte" || fail "img: $(grep '<img' <<< "$p")"
    grep -q '<p>Benvenuti da New &amp; Co, il negozio.' <<< "$p" || grep -q '<p>Benvenuti da New & Co, il negozio.' <<< "$p"; r1=$?
    grep -q 'var s = "<img src=x> Old Name in a script";' <<< "$p" && grep -q '/\* Old Name \*/' <<< "$p" && grep -q '<!-- Old Name in a comment -->' <<< "$p" && grep -q '<textarea>Old Name stays</textarea>' <<< "$p" && [[ $r1 == 0 ]] \
        && pass "replace: in the page's texts — never inside a script, a style, a comment or a textarea" || fail "replace: $(grep -n 'Name' <<< "$p")"
    grep -q '<a class="cta big btn" data-x="a&quot;b">Buy &lt;now&gt;</a>' <<< "$p" && grep -q '<footer><a data-x="a&quot;b" class="btn">Buy &lt;now&gt;</a></footer>' <<< "$p" \
        && pass "a rule inside a rule: two selectors, text set (escaped), a class added, an attribute set (escaped) and one taken away" || fail "cta: $(grep -n 'cta\|footer' <<< "$p")"
    ! grep -q 'id="ad"' <<< "$p" && ! grep -q 'ad <b>here' <<< "$p" && pass "remove: the element and all it holds" || fail "remove: $(grep -n ad <<< "$p")"
    grep -q '<h1>» Ciao <em>mondo</em></h1><p class="sub">sotto il titolo</p>' <<< "$p" && grep -q '<h2>Lista</h2><ul><li>uno<li>due<li>tre</li></ul>' <<< "$p" && pass "prepend, after, before, append — the list's unclosed <li> are understood" || fail "insert: $(grep -n 'h1\|<ul' <<< "$p")"
    grep -q '<nav><a href="/">Home</a>' <<< "$p" && pass "a rule with \"enabled\": false does nothing" || fail "disabled rule"
    [[ "$(page /blog/skip.html | grep -c 'class="sub"')" == 0 ]] && page /blog/skip.html | grep -q 'New & Co\|New &amp; Co' && pass "\"not\" on the group: its rules skip that address, the others still apply" || fail "not"
    [[ "$(page / | grep -c 'class="sub"')" == 0 ]] && page / | grep -q '<title>Post</title>' && page / | grep -q 'rel="canonical" href="http://shop.test/"' && pass "another address: only the rules that match it" || fail "match"
    # What is not changed is the app's, byte for byte.
    diff <(sed -e '5,7d' "$S/www/shop/index.html") <(page / | sed -e '5,7d') > "$S/diff.out"; n=$(grep -c '^[<>]' "$S/diff.out" || true)
    [[ "$n" -le 12 ]] && ! grep -q '^[<>] <script\|^[<>] <style\|^[<>] <!--\|^[<>] <nav' "$S/diff.out" && pass "everything a rule does not touch is given back as the app wrote it" || fail "untouched: $n lines differ: $(head -20 "$S/diff.out")"
    hd=$(get -D - -o /dev/null "http://127.0.0.1:18810/blog/post.html")
    grep -qi '^x-robots-tag: all' <<< "$hd" && ! grep -qi '^content-length:\|^etag:' <<< "$hd" && grep -qi '^transfer-encoding: chunked' <<< "$hd" && pass "headers: the rule's header is set; a rewritten page has no Content-Length or ETag of the old one" || fail "headers: $hd"
    get -D - -o /dev/null "http://127.0.0.1:18810/a.txt" | grep -qi '^x-robots-tag: all' && [[ "$(page /a.txt)" == "plain Old Name" ]] && pass "an answer that is not a page gets the header, and its body is untouched" || fail "txt"
    cmp -s <(page /img/a.png) "$S/www/shop/img/a.png" && pass "a binary file goes through byte for byte" || fail "binary"
    [[ "$(get -H 'Accept-Encoding: gzip' "http://127.0.0.1:18810/blog/post.html" | gunzip 2>/dev/null | grep -c 'Ciao mondo | Shop')" == 1 ]] && pass "a rewritten page is still compressed for who asks" || fail "gzip"
    [[ "$(get -I "http://127.0.0.1:18810/blog/post.html" | head -1)" == *"200"* ]] && pass "HEAD is answered" || fail "head request"
    cmp -s <(page /latin.html) "$S/www/shop/latin.html" && pass "a page that is not UTF-8 goes through untouched (an é in ISO-8859-1 is not broken)" || fail "latin file"
    cmp -s <(page /big.html) "$S/www/shop/big.html" && pass "a page over 3 MB goes through untouched, whole" || fail "big: $(page /big.html | wc -c) vs $(wc -c < "$S/www/shop/big.html")"
    if [[ -n "$REAL_PHP" ]]; then
        p=$(page "/app/hello?a=1"); grep -q '<p>New & Co asked for /app/hello?a=1</p>' <<< "$p" && grep -q '<p>row 299</p>' <<< "$p" && grep -q 'rel="canonical" href="http://shop.test/app/hello"' <<< "$p" \
            && pass "a page the app makes behind a proxy, sent in pieces: rewritten whole (300 rows, the canonical added)" || fail "proxy: ${p:0:300}"
        [[ "$(page /app/json | jq -r '.name')" == "Old Name" ]] && pass "JSON from the app: untouched" || fail "json: $(page /app/json | head -c 100)"
        page /app/latin | grep -q 'Old Name' && pass "a page the app declares as ISO-8859-1: untouched" || fail "latin app"
        page /app/missing | grep -q 'Old Name' && pass "a 404 page: untouched" || fail "404"
    fi
    for i in $(seq 40); do echo "$i"; done | xargs -P 8 -I{} "${RC[@]}" -H "Host: shop.test" -o "$S/t-{}.out" "http://127.0.0.1:18810/blog/post.html"
    [[ "$(sha256sum "$S"/t-*.out | cut -d' ' -f1 | sort -u | wc -l)" == 1 && "$(ls "$S"/t-*.out | wc -l)" == 40 ]] && grep -q 'Ciao mondo | Shop' "$S/t-1.out" && pass "40 requests at once, two workers: 40 identical pages" || fail "concurrency"
    [[ "$("${RC[@]}" -H 'Host: blog.test' http://127.0.0.1:18810/)" == *"Old Name"* ]] && pass "another app, with no Optimizer, is not touched" || fail "other app"
    echo "--- redirects"
    hd=$(get -D - -o /dev/null "http://127.0.0.1:18810/vecchia?utm=1"); grep -q '^HTTP/1.1 301' <<< "$hd" && grep -qiE '^location: http://shop.test(:18810)?/blog/post.html\?utm=1' <<< "$hd" && pass "301, and the visitor's query follows" || fail "301: $hd"
    hd=$(get -D - -o /dev/null "http://127.0.0.1:18810/old-blog/2020/x.html"); grep -q '^HTTP/1.1 302' <<< "$hd" && grep -qiE '^location: http://shop.test(:18810)?/blog/2020/x.html' <<< "$hd" && pass "a folder with /*: 302, the rest of the address kept" || fail "302: $hd"
    [[ "$(get -o /dev/null -w '%{http_code}' "http://127.0.0.1:18810/vecchia2")" == 404 ]] && pass "an address that only looks like one: not redirected" || fail "near miss"
    echo "--- preview, the key"
    o=$(op shop preview /blog/post.html)
    [[ "$o" == *"--- the app's page"*"+++ what a visitor gets"*"-<title>Post</title>"*"+<title>Ciao mondo | Shop</title>"* ]] && pass "preview <path>: the app's page and what a visitor gets, as a diff" || fail "preview: ${o:0:400}"
    j=$(opj shop preview /blog/post.html --json); jq -e '.changed and .draft == false and .added > 5 and .removed > 5 and (.before | contains("<title>Post</title>")) and (.after | contains("Ciao mondo | Shop")) and .before_bytes > 500' <<< "$j" >/dev/null && pass "preview --json: both pages, the diff, how many lines changed" || fail "preview json: ${j:0:300}"
    o=$(op shop preview /a.txt); [[ "$o" == *"No rule changes /a.txt"* ]] && pass "preview of something no rule changes: said" || fail "preview none: $o"
    o=$(op shop preview 'blog'); [[ "$o" == *"preview <path>"* ]] && pass "preview of what is not a path: refused" || fail "preview bad: $o"
    key=$(jq -r '.shop.optimizer.key' "$S/cfg/apps.json")
    cmp -s <(get -H "X-Cipi-Optimizer: off:${key}" "http://127.0.0.1:18810/blog/post.html") "$S/www/shop/blog/post.html" && pass "with the app's key, the page as the app makes it — byte for byte" || fail "off with key"
    get -H "X-Cipi-Optimizer: off:nope" "http://127.0.0.1:18810/blog/post.html" | grep -q 'Ciao mondo | Shop' && get -H "X-Cipi-Optimizer: off" "http://127.0.0.1:18810/blog/post.html" | grep -q 'Ciao mondo | Shop' \
        && pass "without the key, a visitor cannot ask for the page as it was" || fail "off without key"
    d='{"rules":[{"id":"d","set":{"title":"DRAFT TITLE"}}]}'
    o=$(op shop preview /blog/post.html "$d"); [[ "$o" == *"+<title>DRAFT TITLE</title>"* ]] && pass "preview with rules that are not applied: what they would do" || fail "draft: ${o:0:300}"
    page /blog/post.html | grep -q 'Ciao mondo | Shop' && ! page /blog/post.html | grep -q 'DRAFT' && jq -e '.rules | length == 5' "$SRC" >/dev/null && jq -e '.shop.optimizer.version == 1' "$S/cfg/apps.json" >/dev/null \
        && pass "a draft changes nothing for visitors, nor the app's file, nor what is applied" || fail "draft leaked"
    get -H "X-Cipi-Optimizer: draft:nope" "http://127.0.0.1:18810/blog/post.html" | grep -q 'Ciao mondo | Shop' && pass "and nobody without the key sees it" || fail "draft without key"
    o=$(op shop preview / '{"rules":[{"select":"x::y","text":"a"}]}'); [[ "$o" == *"is not understood"* ]] && pass "a draft that is refused: the reason" || fail "bad draft: $o"
fi

echo "--- translations"
mkdir -p "$S/home/shop/optimizer/tm"
echo '{"Benvenuti da Old Name, il negozio.":"Welcome to Old Name, the shop.","Ciao":"Hello","mondo":"<i>world</i>","Home":"Home page","Una sedia":"A chair","Cerca":"Search","Cerca qui":"Search here","Post":"Post (en)","Benvenuti":"Welcome","Compra":"Buy"}' > "$S/home/shop/optimizer/tm/en.json"
jq '. + {translations: {source: "it", languages: ["en", "de"], skip: ["/api/*"], collect: true}} | .rules |= map(select(.id != "blog" and .id != "titoli"))' "$SRC" > "$SRC.new" && mv "$SRC.new" "$SRC"
o=$(op shop apply); [[ "$o" == *"translated into en, de"* ]] && pass "apply with translations" || fail "apply i18n: $o"
grep -q 'map $request_uri $cipi_opt_shop_lang' "$S/etc/cipi-optimizer/shop.http.conf" && grep -qx 'set $cipi_opt_lang $cipi_opt_shop_lang;' "$S/etc/cipi-optimizer/shop.server.conf" && grep -q 'rewrite "^/(?:en|de)/?(.*)$" /$1 last;' "$S/etc/cipi-optimizer/shop.rewrite.conf" && grep -q 'map $cipi_opt_lang $cipi_opt_request_uri' "$S/etc/conf.d/cipi-optimizer.conf" && pass "a language is a folder in front of the address: nginx takes it off before asking the app" || fail "i18n nginx"
if live; then
    p=$(page "/en/blog/post.html")
    grep -q '<html lang="en">' <<< "$p" && grep -q '<p>Welcome to New & Co, the shop.' <<< "$p" && grep -q '<h1>Hello <em><i>world</i></em></h1>' <<< "$p" && grep -q '<title>Post (en)</title>' <<< "$p" \
        && pass "/en/…: the app's page, its texts from the memory (and the replacements after) — the page's language set, a translation may hold markup" || fail "translate: $(grep -n 'html lang\|<h1\|<title\|<p>' <<< "$p" | head -8)"
    grep -q 'alt="A chair"' <<< "$p" && grep -q 'value="Search"' <<< "$p" && grep -q 'placeholder="Search here"' <<< "$p" && pass "alt, a button's value, a placeholder: translated too" || fail "attrs: $(grep -n 'alt=\|value=\|placeholder' <<< "$p")"
    grep -q '<span translate="no">Benvenuti</span>' <<< "$p" && grep -q '<p>Secondo paragrafo &amp; altro' <<< "$p" && pass "translate=\"no\" is respected; a text the memory does not have stays as it is" || fail "notranslate"
    grep -q '<a href="/en/">Home page</a>' <<< "$p" && grep -q '<a href="/en/blog/post.html?x=1&amp;y=2">' <<< "$p" && grep -q '<a href="/img/a.png">' <<< "$p" && grep -q '<a href="https://other.example/">' <<< "$p" && grep -q '<a href="/api/x">' <<< "$p" && grep -q '<form action="/en/search">' <<< "$p" \
        && pass "the page's own links and forms follow the language — not a file, another site, or an address left out (skip)" || fail "links: $(grep -n 'href=\|action=' <<< "$p" | head -8)"
    grep -q '<link rel="alternate" hreflang="it" href="http://shop.test/blog/post.html">' <<< "$p" && grep -q 'hreflang="en" href="http://shop.test/en/blog/post.html"' <<< "$p" && grep -q 'hreflang="de" href="http://shop.test/de/blog/post.html"' <<< "$p" && grep -q 'hreflang="x-default"' <<< "$p" \
        && grep -q 'rel="canonical" href="http://shop.test/en/blog/post.html"' <<< "$p" && pass "hreflang for every language, and a canonical of its own" || fail "hreflang: $(grep -n 'alternate\|canonical' <<< "$p")"
    get -D - -o /dev/null "http://127.0.0.1:18810/en/blog/post.html" | grep -qi '^content-language: en' && pass "Content-Language says it" || fail "content-language"
    page /blog/post.html | grep -q '<html lang="it">' && page /blog/post.html | grep -q 'hreflang="en"' && page /blog/post.html | grep -q '<a href="/">Home</a>' && pass "the page in its own language: as it was, with the alternates added" || fail "source lang"
    page /de/blog/post.html | grep -q '<html lang="de">' && page /de/blog/post.html | grep -q '<p>Benvenuti da New' && pass "a language with an empty memory: the app's texts, the language's addresses" || fail "de"
    [[ "$(get -o /dev/null -w '%{http_code}' "http://127.0.0.1:18810/fr/blog/post.html")" == 404 ]] && pass "a language that is not one of them is an address like any other (404)" || fail "fr"
    [[ "$(page /en | grep -c '<html lang="en">')" == 1 ]] && pass "/en alone is the home page" || fail "/en"
    if [[ -n "$REAL_PHP" ]]; then
        page "/en/app/hello?a=1" | grep -q 'asked for /app/hello?a=1' && pass "the app is asked for the address it knows (/app/hello), with the query" || fail "uri: $(page '/en/app/hello?a=1' | head -c 200)"
        get -D - -o /dev/null "http://127.0.0.1:18810/en/app/redirect" | grep -qiE '^location: (http://shop.test(:18810)?)?/en/app/hello\?from=redirect' && pass "a redirect the app sends to one of its own addresses keeps the language" || fail "location: $(get -D - -o /dev/null http://127.0.0.1:18810/en/app/redirect | grep -i location)"
        get -D - -o /dev/null "http://127.0.0.1:18810/app/redirect" | grep -qiE '^location: (http://shop.test(:18810)?)?/app/hello\?from=redirect' && pass "and without a language it is as the app sent it" || fail "location plain"
    fi
    j=$(opj shop missing --json); jq -e '.count >= 2 and ([.missing[] | select(.lang == "en") | .text] | index("Secondo paragrafo &amp; altro") != null) and ([.missing[] | select(.lang == "en") | .text] | index("Benvenuti da Old Name, il negozio.") == null) and ([.missing[] | select(.lang == "de") | .text] | index("Ciao") != null)' <<< "$j" >/dev/null \
        && pass "missing --json: the texts visitors saw that had no translation (collect), by language" || fail "missing: ${j:0:400}"
    [[ "$(get -o /dev/null -w '%{http_code}' "http://127.0.0.1:18810/.cipi-optimizer/missing")" == 404 ]] && pass "that list is not for visitors (404 without the key)" || fail "missing public"
    o=$(op shop tm en set '{"Secondo paragrafo &amp; altro":"Second paragraph &amp; more","Home":null}'); [[ "$o" == *"translations in en"* ]] && jq -e '.["Secondo paragrafo &amp; altro"] == "Second paragraph &amp; more" and (has("Home") | not) and .Ciao == "Hello"' "$S/home/shop/optimizer/tm/en.json" >/dev/null \
        && pass "tm en set: translations added, one taken away (null), the others kept — in the app's own file" || fail "tm set: $o"
    page /en/blog/post.html | grep -q 'Secondo paragrafo' && pass "…and nothing changes for visitors until apply" || fail "tm before apply"
    op shop apply >/dev/null; page /en/blog/post.html | grep -q '<p>Second paragraph &amp; more' && page /en/blog/post.html | grep -q '<a href="/en/">Home</a>' && pass "after apply: the new translation is in the page, the removed one is not" || fail "tm after apply"
    jq -e '.language == "en" and .count == 10 and (.translations | type) == "object"' <<< "$(opj shop tm en --json)" >/dev/null && pass "tm en --json: the memory" || fail "tm json"
    o=$(op shop tm EN); [[ "$o" == *"tm <language>"* ]] && pass "a language that is not one: refused" || fail "tm bad: $o"
    opj shop missing --clear --json >/dev/null; jq -e '.count == 0' <<< "$(opj shop missing --json)" >/dev/null && pass "missing --clear empties the list" || fail "missing clear: $(opj shop missing --json | head -c 200)"
fi

echo "--- performance"
mkdir -p "$S/home/shop/current/resources"; printf 'body{margin:0}\nh1{font-size:2rem}\n' > "$S/home/shop/current/resources/critical.css"
echo '{"performance":{"lazy_images":true,"defer_scripts":true,"defer_keep":["jquery"],"preconnect":true,"critical_css":"resources/critical.css","images":["webp","avif"]}}' > "$SRC"
o=$(op shop apply); [[ "$o" == *"performance: critical_css, defer_keep, defer_scripts, images, lazy_images, preconnect"* ]] && pass "apply with performance alone" || fail "apply perf: $o"
if live; then
    p=$(page /blog/post.html)
    grep -q '<img src="/img/a.png" alt="Una sedia" fetchpriority="high">' <<< "$p" && grep -q '<img src="/img/b.png" loading="eager">' <<< "$p" && grep -q '<img src="/img/c.png" loading="lazy" decoding="async">' <<< "$p" \
        && pass "lazy images: the first one is fetched first (it is what a visitor sees), the later ones wait — one that says how it loads is left alone" || fail "lazy: $(grep '<img' <<< "$p")"
    grep -q '<script src="/jquery.js"></script>' <<< "$p" && grep -q '<script src="https://stats.example.org/a.js" defer></script>' <<< "$p" && grep -q '<script>var s' <<< "$p" && pass "defer: the scripts of the head that load a file — but the ones kept (jquery), and never an inline one" || fail "defer: $(grep '<script' <<< "$p")"
    grep -q '<head><style data-cipi-critical>body{margin:0}' <<< "$p" && grep -q '<link rel="stylesheet" href="/app.css" media="print" onload="this.media=&#39;all&#39;"><noscript><link rel="stylesheet" href="/app.css"></noscript>' <<< "$p" \
        || grep -q "<link rel=\"stylesheet\" href=\"/app.css\" media=\"print\" onload=\"this.media='all'\"><noscript><link rel=\"stylesheet\" href=\"/app.css\"></noscript>" <<< "$p"; r=$?
    [[ $r == 0 ]] && grep -q '<head><style data-cipi-critical>body{margin:0}' <<< "$p" && pass "critical CSS: yours, inlined first; the stylesheets load without blocking, with a <noscript> for who has no JavaScript" || fail "critical: $(grep -n 'stylesheet\|critical' <<< "$p")"
    grep -q '<link rel="preconnect" href="https://cdn.example.net" crossorigin>' <<< "$p" && grep -q '<link rel="preconnect" href="https://stats.example.org" crossorigin>' <<< "$p" && [[ "$(grep -o 'rel="preconnect"' <<< "$p" | wc -l)" == 2 ]] && ! grep -q 'preconnect" href="http://wrong.example' <<< "$p" && pass "preconnect: to the other sites the head loads from, once each" || fail "preconnect: $(grep preconnect <<< "$p")"
    [[ "$(get -H 'Accept: image/avif,image/webp,*/*' http://127.0.0.1:18810/img/a.png)" == "AVIF-of-a" && "$(get -H 'Accept: image/webp,*/*' http://127.0.0.1:18810/img/a.png)" == "WEBP-of-a" ]] && cmp -s <(get -H 'Accept: image/png' http://127.0.0.1:18810/img/a.png) "$S/www/shop/img/a.png" \
        && pass "images: a browser that takes AVIF gets the .avif copy, one that takes WebP the .webp, the others the file itself" || fail "images"
    [[ "$(get -H 'Accept: image/avif,image/webp' http://127.0.0.1:18810/img/b.png)" == "WEBP-of-b" ]] && hd=$(get -D - -o /dev/null -H 'Accept: image/avif' http://127.0.0.1:18810/img/a.png) && grep -qi '^content-type: image/avif' <<< "$hd" && grep -qi '^vary: Accept' <<< "$hd" \
        && pass "no .avif copy: the .webp one; the answer says its type and that it varies by Accept" || fail "images fallback: $hd"
    [[ "$(get -o /dev/null -w '%{http_code}' -H 'Accept: image/webp' http://127.0.0.1:18810/img/none.png)" == 404 ]] && pass "an image that is not there is still a 404" || fail "image 404"
fi
printf '%s\n' '#!/bin/bash' 'while [[ $# -gt 0 ]]; do case "$1" in -o) out="$2"; shift ;; -q|-quiet) ;; [0-9]*) ;; *) in="$1" ;; esac; shift; done' '[[ "$in" == *b.png ]] && { head -c 99999 /dev/zero > "$out"; exit 0; }' 'printf "small" > "$out"' > "$S/bin/cwebp"; chmod +x "$S/bin/cwebp"
rm -f "$S/www/shop/img/"*.webp "$S/www/shop/img/"*.avif; mkdir -p "$S/home/shop/current/public"; cp "$S/www/shop/img/a.png" "$S/www/shop/img/b.png" "$S/home/shop/current/public/"
o=$(op shop images --formats=webp)
[[ "$o" == *"2 images looked at, 1 smaller copies kept (webp)"* && -f "$S/home/shop/current/public/a.png.webp" && ! -e "$S/home/shop/current/public/b.png.webp" ]] && [[ -z "$(ls "$S/home/shop/current/public" | grep cipi-tmp || true)" ]] \
    && pass "images: a .webp copy next to each image — kept only when it is smaller, nothing left behind" || fail "images cmd: $o / $(ls "$S/home/shop/current/public")"
o=$(op shop images --formats=gif); [[ "$o" == *"--formats is webp, avif"* ]] && pass "images --formats=gif: refused" || fail "formats: $o"

echo "--- versions, rollback, off, what goes wrong"
j=$(opj shop versions --json); n=$(jq '.versions | length' <<< "$j"); cur=$(jq '.current' <<< "$j")
[[ "$n" -ge 3 && "$cur" == "$(jq '.versions[0].version' <<< "$j")" ]] && [[ "$(op shop versions)" == *"← now"* ]] && pass "versions: what was applied and when, the one in force marked" || fail "versions: $j"
jq -e '.performance.lazy_images == true' <<< "$(opj shop show)" >/dev/null && pass "show: the rules as they are applied" || fail "show"
o=$(op shop rollback 1); [[ "$o" == *"as it was at version 1 (applied again as a new version)"* ]] && jq -e '(.rules | length) == 5 and (.redirects | length) == 2' "$SRC" >/dev/null && jq -e --argjson c "$cur" '.shop.optimizer.version == $c + 1' "$S/cfg/apps.json" >/dev/null \
    && pass "rollback 1: the rules of version 1 again — applied as a new version, and written back to the app's file" || fail "rollback: $o"
live && { page /blog/post.html | grep -q 'Ciao mondo | Shop' && pass "and the pages are as they were then" || fail "rollback live"; }
o=$(op shop rollback 999); [[ "$o" == *"No such version"* ]] && pass "rollback to a version that is not there: said" || fail "rollback 999: $o"
before=$(cat "$S/etc/sites/shop"); sb=$(jq -c '.shop.optimizer' "$S/cfg/apps.json"); cb=$(sha256sum "$S/cfg/optimizer/shop.json" | cut -d' ' -f1)
echo '{"rules":[{"id":"x","set":{"title":"NEVER"}}]}' > "$SRC"
cat "$S/bin/nginx" > "$S/bin/nginx.real"
printf '%s\n' '#!/bin/bash' "n=\$(cat '$S/n' 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > '$S/n'" "[[ \"\$n\" == 2 ]] && { echo 'nginx: [emerg] refused by the test' >&2; exit 1; }" "exec bash '$S/bin/nginx.real' \"\$@\"" > "$S/bin/nginx"
rm -f "$S/n"; o=$(op shop apply)
[[ "$o" == *"nginx refused the configuration — nothing changed"* && "$(cat "$S/etc/sites/shop")" == "$before" && "$(jq -c '.shop.optimizer' "$S/cfg/apps.json")" == "$sb" && "$(sha256sum "$S/cfg/optimizer/shop.json" | cut -d' ' -f1)" == "$cb" ]] \
    && pass "a change nginx refuses: the vhost, the compiled rules and the app's state are as they were" || fail "nginx refuse: $o"
cat "$S/bin/nginx.real" > "$S/bin/nginx"; rm -f "$S/bin/nginx.real" "$S/n"
touch "$S/reload-fails"; o=$(op shop apply); rm -f "$S/reload-fails"; [[ "$o" == *"reload nginx failed"* && "$(jq -c '.shop.optimizer' "$S/cfg/apps.json")" == "$sb" ]] && pass "a reload that fails: as it was" || fail "reload fail: $o"
touch "$S/refuse"; o=$(op shop apply); rm -f "$S/refuse"; [[ "$o" == *"already invalid"* ]] && pass "nginx already broken: nothing touched" || fail "broken: $o"
live && { ! page /blog/post.html | grep -q NEVER && pass "visitors never saw the rules that were not applied" || fail "leak after failed apply"; }
: > "$S/calls.log"; o=$(op shop off)
[[ "$o" == *"Optimizer is off for 'shop'"* ]] && cmp -s "$S/etc/sites/shop" "$S/shop.vhost.before" && [[ ! -e "$S/etc/cipi-optimizer/shop.server.conf" && ! -e "$S/etc/conf.d/cipi-optimizer.conf" && -f "$SRC" ]] && jq -e '.shop.optimizer.enabled == false' "$S/cfg/apps.json" >/dev/null \
    && pass "off: the vhost is back byte for byte, nginx's files are gone (it was the only app) — the rules stay in the app's home" || fail "off: $o"
live && { cmp -s <(page /blog/post.html) "$S/www/shop/blog/post.html" && [[ "$(get -o /dev/null -w '%{http_code}' http://127.0.0.1:18810/vecchia)" == 404 ]] && pass "and the pages are the app's own again, the redirects gone" || fail "off live"; }
o=$(op shop off); [[ "$o" == *"already off"* ]] && pass "off twice: already" || fail "off twice: $o"
o=$(op shop preview /); [[ "$o" == *"The Optimizer is off"* ]] && pass "preview while off: says to turn it on" || fail "preview off: $o"
echo '{"redirects":[{"from":"/solo","to":"/blog/post.html"}],"performance":{"images":["webp"]}}' > "$SRC"
o=$(OPT_NGX_MAIN="$S/none.conf" op shop on); v=$(cat "$S/etc/sites/shop")
[[ "$o" == *"Optimizer is on for 'shop': 1 redirect(s) · performance: images"* ]] && ! grep -q 'js_' <<< "$v" && ! grep -q 'js_' "$S/etc/conf.d/cipi-optimizer.conf" "$S/etc/cipi-optimizer/shop.http.conf" "$S/etc/cipi-optimizer/shop.server.conf" && grep -q 'shop.rewrite.conf' <<< "$v" \
    && pass "without the engine: redirects and image formats work — nothing of the JavaScript module is written" || fail "no engine on: $o / $(grep -c js_ <<< "$v")"
echo '{"rules":[{"set":{"title":"x"}}]}' > "$SRC"; o=$(OPT_NGX_MAIN="$S/none.conf" op shop apply); [[ "$o" == *"they need the engine"* ]] && pass "…and rules that change pages are refused until it is installed" || fail "no engine apply: $o"
jq -e '.apps | length == 2 and (.[] | select(.app == "shop") | .enabled) and (.[] | select(.app == "blog") | .enabled == false)' <<< "$(opj list --json)" >/dev/null && [[ "$(op)" == *"blog"*"off"*"shop"*"on"* ]] && pass "list: every app, on or off" || fail "list: $(opj list --json)"
fn optimizer_remove_app shop >/dev/null; [[ ! -e "$S/cfg/optimizer/shop.json" && ! -e "$S/etc/cipi-optimizer/shop.rewrite.conf" && ! -d "$S/cfg/optimizer/versions/shop" ]] && pass "an app that is deleted: its compiled rules, its versions and nginx's files go with it" || fail "remove app"

echo "--- a vhost as lib/app.sh writes it"
printf '%s\n' 'server {' '    listen 80;' '    listen [::]:80;' '    server_name lara.test www.lara.test;' '    root /home/lara/current/public;' '    index index.php;' \
    '    location ^~ /.well-known/acme-challenge/ {' '        default_type "text/plain";' '        try_files $uri =404;' '    }' \
    '    location = /.cipi-waf/in {' '        internal;' '        proxy_pass http://cipi_waf$request_uri;' '    }' '    location @cipi_waf_ok {' '        try_files /.cipi-waf/none $cipi_waf_uri$is_args$args;' '    }' \
    '    location / {' '        try_files $uri $uri/ /index.php?$query_string;' '    }' '    location = /favicon.ico { access_log off; log_not_found off; }' \
    '    location ~ \.php$ {' '        fastcgi_pass unix:/run/php/lara.sock;' '        fastcgi_param SCRIPT_FILENAME $realpath_root$fastcgi_script_name;' '        include fastcgi_params;' '        fastcgi_hide_header X-Powered-By;' '    }' '}' > "$S/etc/sites/lara"
jq '. + {"lara":{"php":"8.5","domain":"lara.test","optimizer":{"enabled":true,"summary":{"engine":true,"i18n":true}}}}' "$S/cfg/apps.json" > "$S/cfg/apps.json.new" && mv "$S/cfg/apps.json.new" "$S/cfg/apps.json"
: > "$S/etc/cipi-optimizer/lara.server.conf"; fn optimizer_vhost_finish lara >/dev/null; v=$(cat "$S/etc/sites/lara")
[[ "$(grep -c 'js_body_filter' <<< "$v")" == 2 ]] && sed -n '/location ~ \\.php\$ {/,/^    }/p' <<< "$v" | grep -q 'js_header_filter' && sed -n '/location \/ {/,/^    }/p' <<< "$v" | grep -q 'js_header_filter' \
    && ! sed -n '/cipi-waf\/in/,/^    }/p' <<< "$v" | grep -q 'js_' && ! sed -n '/@cipi_waf_ok/,/^    }/p' <<< "$v" | grep -q 'js_' \
    && pass "the engine goes where PHP-FPM answers and where files are served — not in the WAF's own locations" || fail "lara filters: $v"
[[ "$(sed -n '/location ~ \\.php\$ {/,/^    }/p' <<< "$v" | grep -v '^    }' | tail -n 1)" == '        fastcgi_param REQUEST_URI $cipi_opt_request_uri;' ]] && [[ "$(grep -c 'REQUEST_URI \$cipi_opt_request_uri' <<< "$v")" == 1 ]] \
    && pass "with translations, PHP is told the address it knows — the last parameter of its location, so it wins" || fail "request_uri: $(sed -n '/location ~ \\.php\$ {/,/^    }/p' <<< "$v")"
grep -q '    location = /favicon.ico { access_log off; log_not_found off; }' <<< "$v" && [[ "$(grep -c '^    listen 80;$' <<< "$v")" == 1 ]] && pass "what it does not concern is as it was" || fail "lara untouched"
bash -c "$H nginx_vhost_apply_tls '$S/etc/sites/lara' /c.pem /k.pem redirect /var/log/x" && grep -q 'listen 443 ssl;' "$S/etc/sites/lara" && grep -q 'lara.rewrite.conf' "$S/etc/sites/lara" && pass "and the certificate is applied to it as to any vhost" || fail "tls after optimizer"
grep -q 'optimizer_vhost_finish "\$1"' "${LIB}/app.sh" && grep -q 'optimizer_remove_app "\$app"' "${LIB}/app.sh" && pass "lib/app.sh calls it at every rewrite of a vhost, and at an app's deletion" || fail "app.sh hooks"

echo "--- the command, the panel, the help"
grep -q 'optimizer)  _maybe_cmd_help optimizer' "${ROOT}/cipi" && pass "cipi optimizer is a command" || fail "dispatcher"
grep -q '/usr/local/bin/cipi optimizer \*, ' "${LIB}/cipi-api-sudoers.sh" && pass "the panel may run it" || fail "sudoers"
grep -q '_help_cmd "cipi optimizer <app> preview <path>"' "${ROOT}/cipi" && grep -q 'optimizer)' "${LIB}/completion.sh" && pass "help and completion" || fail "help"
grep -q 'cipi-optimizer.py' "${LIB}/self-update.sh" && grep -q 'lib/optimizer' "${LIB}/self-update.sh" && grep -q 'cipi-install/lib/optimizer' "${ROOT}/setup.sh" && pass "the compiler and the engine are installed with the rest" || fail "install"
if live; then ! grep -E '\[(emerg|alert|crit)\]' "$S/log/error.log" | grep -v 'preallocated memory' | grep -q . && ! grep -q 'cipi optimizer:' "$S/log/error.log" && pass "nothing critical in nginx's log, and the engine never fell back" || fail "nginx log: $(grep -E '\[(emerg|alert|crit)\]|cipi optimizer:' "$S/log/error.log" | grep -v preallocated | head -3)"; fi

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
