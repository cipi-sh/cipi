#!/bin/bash
# Hub (https://hub.web.ap.it) in `cipi git`: a Git host of one's own, over HTTPS and without SSH.
#  - a repository is Hub's when its URL starts with the address saved (cipi git hub-url);
#  - the app gets a deploy token of its own, which reads that repository alone, and the
#    webhook; the server's token never reaches it;
#  - refresh gives it a new token before the old one goes, and a refresh that fails
#    leaves the app reading its repository;
#  - without a token of Hub's on the server: cipi git hub-deploy-token <app> <token>;
#  - the SSH key opens nothing there: nobody is told to add it;
#  - deleted, moved or synced, the app's token follows it.
# cipi app create runs for real on a copy of lib/ whose /home, /etc and /var are a
# temporary folder. Hub is a stub of curl with its API, and Git reads the credentials it
# would send for real. No root, no network. Run from repo root: bash tests/verify-git-hub.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== Hub in cipi git ==="
for c in jq git php; do command -v "$c" >/dev/null 2>&1 || { echo "  (${c} not installed)"; exit 1; }; done

TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "${TMP:?}"' EXIT
B="${TMP}/bin"; F="${TMP}/root"; LIB="${TMP}/lib"
mkdir -p "$B" "${TMP}/cfg" "${TMP}/log" "$F"/home "$F"/etc/{sudoers.d,supervisor/conf.d,nginx/{sites-available,sites-enabled},php/8.4/fpm/pool.d,cron.d} "$F"/var/{log,lib}/cipi "$F"/usr/local/share/cipi
cp -R "${ROOT}/lib" "$LIB"
grep -rlE '/(home|etc|var)/' "$LIB" --include='*.sh' | xargs sed -i -E "s#(^|[^A-Za-z0-9_.}/-])/(home|etc|var)/#\1${F}/\2/#g"
echo '_sd_has_cert() { return 0; }' >> "${LIB}/server-domain.sh"

REAL_GIT=$(command -v git)
stub() { printf '%s\n' '#!/bin/bash' "$2" > "${B}/$1"; chmod +x "${B}/$1"; }
# As the app user: its home is the one Git reads its configuration from.
stub sudo 'u=""; while [[ "${1:-}" == -* ]]; do case "$1" in -u) u="$2"; shift 2 ;; --) shift; break ;; *) shift ;; esac; done
[[ -n "$u" && "$u" != root ]] && export HOME="$FAKE_ROOT/home/$u"; exec "$@"'
stub crontab 'cat >/dev/null 2>&1 < /dev/null; [[ "${3:-}" == -l ]] && exit 1; exit 0'
stub useradd 'mkdir -p "$FAKE_ROOT/home/${!#}"'
stub id 'exit 1'
for c in usermod chown chpasswd chgrp supervisorctl systemctl nginx setfacl certbot sleep ssh-keyscan; do stub "$c" 'exit 0'; done
stub hostname 'echo server.test'
stub ssh-keygen 'while [[ $# -gt 0 ]]; do [[ "$1" == -f ]] && f="$2"; shift; done; [[ "${f:--}" == - ]] && { echo "256 SHA256:test x (ED25519)"; exit 0; }; echo private > "$f"; echo "ssh-ed25519 AAAAC3Nz$RANDOM app@cipi" > "$f.pub"'
# git ls-remote: what Git would send for that URL, and Hub's answer to it.
stub git 'if [[ "${1:-}" == ls-remote ]]; then
  url=""; for a in "$@"; do [[ "$a" == https://* ]] && url="$a"; done
  echo "$url" >> "$HUB/git.log"
  c=$(printf "url=%s\n\n" "$url" | GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/true '"$REAL_GIT"' credential fill 2>/dev/null); pw=$(sed -n "s/^password=//p" <<< "$c")
  repo=${url#*/git/}; repo=${repo%.git}
  ok=$(jq -r --arg r "$repo" --arg t "$pw" "[.[] | select(.repo == \$r and .token == \$t)] | length" "$HUB/tokens.json")
  # Then Git tells its helper that the password was good, or that it was not.
  if [[ "$ok" -ge 1 ]]; then w=approve; else w=reject; fi; [[ -n "$pw" ]] && printf "%s\n\n" "$c" | '"$REAL_GIT"' credential $w
  [[ -n "$pw" ]] || { echo "fatal: could not read Username for $url: terminal prompts disabled" >&2; exit 128; }
  [[ "$url" == *.git && "$ok" -ge 1 && ! -e "$HUB/down" ]] || { echo "fatal: Authentication failed for $url" >&2; exit 128; }
  case "$*" in *refs/heads/none*) exit 2 ;; *--symref*) printf "ref: refs/heads/main\tHEAD\nc0ffee\tHEAD\n" ;; esac
  printf "c0ffee\trefs/heads/main\n"; exit 0
fi
exec '"$REAL_GIT"' "$@"'
# Hub: the API that cipi git calls (hub.web.ap.it/docs/api), with the errors it answers.
cat > "${B}/curl" <<'EOF'
#!/bin/bash
m=GET; d=""; url=""; auth=""
while [[ $# -gt 0 ]]; do case "$1" in
    -X) m="$2"; shift ;; -d) d="$2"; shift ;; -w|--connect-timeout|--max-time) shift ;;
    -H) [[ "$2" == "Authorization: Bearer "* ]] && auth="${2#Authorization: Bearer }"; shift ;;
    https://*) url="$1" ;; esac; shift; done
echo "$m $url" >> "$HUB/api.log"
say() { printf '%s\n%s' "$1" "$2"; exit 0; }
url="${url/hub.example.com:8443/hub.example.com}"
[[ "$url" == https://hub.example.com/api/v1/* && ! -e "$HUB/down" ]] || { echo "curl: (7) no route" >&2; exit 7; }
case "$auth" in
    hub_pat_good) ;;
    hub_pat_git)  say '{"message":"This token is for Git only."}' 403 ;;
    hub_pat_dev)  [[ "$m" == GET && "$url" == */user ]] || say '{"message":"Only owners and maintainers can do this."}' 403 ;;
    *) say '{"message":"Unauthenticated."}' 401 ;;
esac
p="${url#https://hub.example.com/api/v1}"
[[ "$p" == /user ]] && say '{"data":{"name":"Sara"}}' 200
r="${p#/repositories/}"; repo=$(cut -d/ -f1,2 <<< "$r"); what=$(cut -d/ -f3 <<< "$r"); id=$(cut -d/ -f4 <<< "$r")
[[ "$repo" == acme/shop || "$repo" == acme/blog ]] || say '{"message":"Not found."}' 404
f="$HUB/${what//deploy-/}.json"
put() { local t; t=$(jq "$@" "$f") && printf '%s\n' "$t" > "$f"; }
n=$(( $(cat "$HUB/n") + 1 ))
case "$m $what" in
    "GET ") say '{"data":{"full_name":"'"$repo"'"}}' 200 ;;
    "GET webhooks") say "$(jq -c --arg r "$repo" '{data: [.[] | select(.repo == $r) | {id, url}]}' "$f")" 200 ;;
    "POST deploy-tokens")
        echo "$n" > "$HUB/n"; t="hub_dep_T${n}"
        put --arg r "$repo" --arg t "$t" --argjson i "$n" --argjson d "$d" '. + [{id: $i, repo: $r, name: $d.name, token: $t}]'
        say "$(jq -nc --argjson i "$n" --arg t "$t" '{data: {id: $i, token: $t}}')" 201 ;;
    "POST webhooks")
        [[ -e "$HUB/no-hooks" ]] && say '{"message":"Hub calls public addresses only."}' 422
        [[ $(jq --arg r "$repo" --argjson d "$d" '[.[] | select(.repo == $r and .url == $d.url)] | length' "$f") -eq 0 ]] || say '{"message":"This repository already calls this address."}' 422
        echo "$n" > "$HUB/n"
        put --arg r "$repo" --argjson i "$n" --argjson d "$d" '. + [{id: $i, repo: $r, url: $d.url, secret: $d.secret}]'
        say "{\"data\":{\"id\":${n}}}" 201 ;;
    "DELETE deploy-tokens"|"DELETE webhooks")
        [[ $(jq --arg r "$repo" --argjson i "$id" '[.[] | select(.repo == $r and .id == $i)] | length' "$f") -eq 1 ]] || say '{"message":"Not found."}' 404
        put --argjson i "$id" 'map(select(.id != $i))'; say "" 204 ;;
esac
say '{"message":"Not found."}' 404
EOF
chmod +x "${B}/curl"
export FAKE_ROOT="$F" CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log" HOME="$TMP" GIT_CONFIG_SYSTEM=/dev/null
export CIPI_NGINX_AVAILABLE="${F}/etc/nginx/sites-available" CIPI_NGINX_ENABLED="${F}/etc/nginx/sites-enabled"
export CIPI_PHP_ETC="${F}/etc/php" CIPI_WEBHOOK_RECEIVER="${F}/usr/local/share/cipi/webhook.php" CIPI_WEBHOOKS_DIR="${TMP}/webhooks"
unset GIT_CONFIG_GLOBAL XDG_CONFIG_HOME
mkdir -p "$CIPI_WEBHOOKS_DIR"

# Each part starts with a Hub of its own: a new folder, nothing removed.
RUN=0
hub_new() {
    RUN=$((RUN + 1)); export HUB="${TMP}/hub${RUN}"; mkdir -p "$HUB"
    echo '[]' > "$HUB/tokens.json"; echo '[]' > "$HUB/webhooks.json"; echo 10 > "$HUB/n"; : > "$HUB/api.log"; : > "$HUB/git.log"
}
server() { printf '%s\n' "${1:-}" > "${TMP}/cfg/server.json"; }
CONNECTED='{"hub_url":"https://hub.example.com","hub_token":"hub_pat_good","server_domain":"hooks.example"}'
hub_new; server "$CONNECTED"; echo '{}' > "${TMP}/cfg/apps.json"
RUNC=$(cat <<'EOF'
set -euo pipefail
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
source "$CIPI_LIB/common.sh"
source "$CIPI_LIB/app.sh"
source "$CIPI_LIB/git.sh"
source "$CIPI_LIB/server-domain.sh"
ensure_apps_json_api_access() { :; }
log_action() { echo "$*" >> "$CIPI_LOG/actions.log"; }
cipi_notify() { :; }
vault_read() { cat "${CIPI_CONFIG}/$1"; }
vault_write() { local t; t=$(mktemp "${CIPI_CONFIG}/.w.XXXXXX"); cat > "$t" && mv -f "$t" "${CIPI_CONFIG}/$1"; }
reload_nginx() { :; }
reload_php_fpm() { :; }
reload_supervisor() { :; }
install() { local d=0 a last=""; for a in "$@"; do [[ "$a" == -d ]] && d=1; last="$a"; done; if (( d )); then mkdir -p "$last"; else mkdir -p "$(dirname "$last")"; cp "${@: -2:1}" "$last"; fi; }
fpm_pool_hardening() { echo "; hardening"; }
server_ip() { echo 203.0.113.7; }
php_is_installed() { return 0; }
EOF
)
G() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" G "${@:2}" 2>&1 < /dev/null; }
J() { jq -r "$1" "${TMP}/cfg/apps.json"; }
S() { jq -r "$1" "${TMP}/cfg/server.json"; }
H() { jq -c "$2" "$HUB/$1.json"; }
cred() { printf 'url=%s\n\n' "$2" | HOME="$F/home/$1" GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/true "$REAL_GIT" credential fill 2>/dev/null | sed -n 's/^password=//p'; }
REPO=https://hub.example.com/git/acme/shop.git

echo "--- which repositories are Hub's"
q() { G '_git_detect_provider "$1"' "$1"; }
[[ "$(q "$REPO")" == hub && "$(G '_git_parse_repo hub "$1"' "$REPO")" == acme/shop ]] && pass "https://<hub>/git/<project>/<repository>.git: hub, acme/shop" || fail "detect: $(q "$REPO")"
[[ -z "$(q https://git.other.example/git/acme/shop.git)" && -z "$(q https://hub.example.com/acme/shop.git)" && -z "$(q https://hub.example.com.evil.example/git/acme/shop.git)" && -z "$(q https://me:pw@hub.example.com/git/acme/shop.git)" ]] \
    && pass "another host, another path, a longer name, an address with a password in it: not Hub's" || fail "detected too much"
[[ "$(q git@github.com:acme/shop.git)" == github && "$(q https://gitlab.example.com/git/shop.git)" == gitlab && "$(q https://github.com/git/git.git)" == github ]] && pass "the others are what they were" || fail "others: $(q https://gitlab.example.com/git/shop.git)"
server '{"hub_url":"https://gitlab-like.example.com/hub","hub_token":"hub_pat_good"}'
[[ "$(q https://gitlab-like.example.com/hub/git/git/shop.git)" == hub && "$(G '_git_parse_repo hub "$1"' https://gitlab-like.example.com/hub/git/git/shop.git)" == git/shop ]] && pass "a Hub under a path, on a domain called gitlab, with a project called git" || fail "odd address"
server '{}'
[[ -z "$(q "$REPO")" ]] && pass "no address saved: no guess" || fail "guessed"

echo "--- cipi git hub-url, hub-token, status, remove-hub"
for bad in http://hub.example.com hub.example.com 'https://hub.example.com/?a=1' 'https://a@hub.example.com'; do
    out=$(G 'git_command hub-url "$1"' "$bad"); [[ "$(S '.hub_url // "none"')" == none ]] && grep -q 'it starts with https://' <<< "$out" || fail "accepted ${bad}: ${out}"
done; pass "https:// only, and an address only: the tokens travel to it"
out=$(G 'git_command hub-url https://Hub.Example.com/'); [[ "$(S .hub_url)" == https://hub.example.com ]] && grep -q "'Use the API too'): cipi git hub-token <token>" <<< "$out" && pass "hub-url: saved, and the next command" || fail "hub-url: ${out}"
out=$(G 'git_command status'); grep -q 'Hub  *○ no token → https://hub.example.com' <<< "$out" && pass "status: an address without a token" || fail "status 1: ${out}"
out=$(G 'git_command hub-token hub_pat_git'); [[ "$(S '.hub_token // "none"')" == none ]] && grep -q "this token is for Git only — make one with 'Use the API too' ticked" <<< "$out" && pass "a token for Git only is refused, and why" || fail "git only: ${out}"
G 'git_command hub-token hub_pat_good' >/dev/null
out=$(G 'git_command hub-token hub_pat_typo'); [[ "$(S .hub_token)" == hub_pat_good ]] && grep -q 'refused the token (HTTP 401)' <<< "$out" && grep -q 'from before is still saved' <<< "$out" && pass "a mistyped one does not take the place of the one that works" || fail "typo: ${out}"
out=$(G 'git_command status'); grep -q 'Hub  *● connected (hub_...good) → https://hub.example.com' <<< "$out" && ! grep -q hub_pat_good <<< "$out" && pass "status: connected, the token masked" || fail "status 2: ${out}"
: > "$HUB/down"; out=$(G 'git_command hub-token hub_pat_later'); [[ "$(S .hub_token)" == hub_pat_later ]] && grep -q 'the token is saved, not checked' <<< "$out" && pass "a Hub that does not answer: saved, and said" || fail "down: ${out}"
G 'git_command remove-hub' >/dev/null; [[ "$(S '[.hub_url, .hub_token] | map(. // "none") | join(",")')" == none,none ]] && pass "remove-hub forgets both" || fail "remove-hub: $(S .)"

echo "--- cipi app create with a repository on Hub"
hub_new; server "$CONNECTED"
out=$(G 'app_create --custom --user=shop --domain=shop.example.com --repository="$1" --php=8.4 --no-db' "$REPO")
tok=$(H tokens '.[0].token' | tr -d '"')
[[ "$(H tokens '[.[] | {repo, name}]')" == '[{"repo":"acme/shop","name":"cipi:shop"}]' && "$(J .shop.git_provider)" == hub && "$(J .shop.git_deploy_key_id)" == "$(H tokens '.[0].id')" ]] && pass "a deploy token, cipi:shop, on that repository" || fail "token: ${out} / $(H tokens .)"
[[ "$(cred shop "$REPO")" == "$tok" && "$(cat "$F/home/shop/.cipi/git-credentials")" == "https://cipi:${tok}@hub.example.com/git/acme/shop.git" && "$(stat -c %a "$F/home/shop/.cipi/git-credentials")" == 600 && "$(stat -c %a "$F/home/shop/.cipi")" == 700 ]] \
    && pass "the app's Git sends it; the file is the app user's alone (600)" || fail "credentials: $(ls -la "$F/home/shop/.cipi")"
[[ -z "$(cred shop https://hub.example.com/git/acme/blog.git)" && -z "$(cred shop https://github.com/acme/shop.git)" ]] && pass "for that repository, and for no other of the same Hub" || fail "sent elsewhere"
! grep -rq hub_pat_good "$F/home" && pass "the server's token is nowhere in the app's home" || fail "server token leaked"
sec=$(J .shop.webhook_token)
[[ "$(H webhooks '[.[] | {repo, url, secret}]')" == '[{"repo":"acme/shop","url":"https://webhooks.hooks.example/shop","secret":"'"$sec"'"}]' && "$(J .shop.git_webhook_id)" == "$(H webhooks '.[0].id')" ]] && pass "the webhook, on the server's domain, with the app's secret" || fail "webhook: $(H webhooks .)"
grep -q 'hub auto-configured ✓' <<< "$out" && grep -q "Repository reachable — branch 'main' found" <<< "$out" && ! grep -qi 'ssh-ed25519\|deploy key.*add it' <<< "$out" && ! grep -q "${tok}" <<< "$out" && pass "the summary: configured, reachable, no SSH key to add, the token not printed" || fail "summary: ${out}"
! grep -q "${tok}\|hub_pat" "${TMP}/log/actions.log" "${TMP}/cfg/apps.json" && pass "no token in the log or in apps.json" || fail "token logged"

echo "--- cipi git refresh"
id1=$(J .shop.git_deploy_key_id); wh1=$(J .shop.git_webhook_id); key1=$(cat "$F/home/shop/.ssh/id_ed25519.pub")
# The same app on another server: a token with the same name, which is not this one's to remove.
other=$(jq '. + [{id: 900, repo: "acme/shop", name: "cipi:shop", token: "hub_dep_Other"}]' "$HUB/tokens.json"); echo "$other" > "$HUB/tokens.json"
out=$(G 'git_refresh_app shop')
id2=$(J .shop.git_deploy_key_id)
[[ "$id2" != "$id1" && "$(H tokens '[.[].id] | sort')" == "[${id2},900]" && "$(cred shop "$REPO")" == "$(H tokens ".[] | select(.id == ${id2}) | .token" | tr -d '"')" ]] && pass "a new token, the old one gone, the one of another server left alone" || fail "refresh: ${out} / $(H tokens .)"
[[ "$(H webhooks length)" == 1 && "$(J .shop.git_webhook_id)" != "$wh1" ]] && grep -q 'shop: deploy token + webhook refreshed' <<< "$out" && pass "one webhook, made again" || fail "refresh webhook: $(H webhooks .)"
before=$(cat "$F/home/shop/.cipi/git-credentials"); server "${CONNECTED/hub_pat_good/hub_pat_expired}"
out=$(G 'git_refresh_app shop || echo "rc=$?"')
[[ "$(cat "$F/home/shop/.cipi/git-credentials")" == "$before" && "$(cat "$F/home/shop/.ssh/id_ed25519.pub")" == "$key1" && "$(H tokens "[.[] | select(.id == ${id2})] | length")" == 1 ]] && grep -q 'rc=1' <<< "$out" && grep -q 'HTTP 401.*cipi git hub-token <token>' <<< "$out" \
    && pass "the server's token expired: it says so, and the app keeps its token and its SSH key" || fail "refresh, expired: ${out}"
server "${CONNECTED/hub_pat_good/hub_pat_dev}"; out=$(G 'git_refresh_app shop || echo "rc=$?"')
grep -q "HTTP 403): Only owners and maintainers can do this.*'Use the API too'" <<< "$out" && [[ "$(cat "$F/home/shop/.cipi/git-credentials")" == "$before" ]] && pass "a token whose owner cannot manage the repository: what Hub said, and what it takes" || fail "refresh, role: ${out}"
server '{"server_domain":"hooks.example"}'; out=$(G 'git_refresh_app shop || echo "rc=$?"'); grep -q 'no hub credentials — skipped (cipi git hub-url <url> && cipi git hub-token <token>)' <<< "$out" && pass "after remove-hub: the two commands" || fail "refresh, removed: ${out}"
server "$CONNECTED"

echo "--- a webhook that Hub has from before, or does not take"
G 'app_unset shop git_webhook_id; _git_add_webhook hub acme/shop https://webhooks.hooks.example/shop another-secret-of-16' >/dev/null
[[ "$(H webhooks '[.[].secret]')" == '["another-secret-of-16"]' ]] && pass "the same address: made again with the secret the app has now" || fail "duplicate: $(H webhooks .)"
: > "$HUB/no-hooks"; out=$(G '_git_add_webhook hub acme/blog https://webhooks.hooks.example/shop another-secret-of-16 || echo "rc=$?"'); grep -q 'Hub webhook failed (HTTP 422): Hub calls public addresses only.' <<< "$out" && grep -q 'rc=1' <<< "$out" && pass "refused: what Hub said" || fail "refused: ${out}"
out=$(G '_git_add_deploy_key hub acme/nothing cipi:shop "" || echo "rc=$?"'); grep -q "'acme/nothing' is not visible to the saved token" <<< "$out" && pass "a repository the token does not see: said" || fail "404: ${out}"

echo "--- the file is written by Cipi alone"
# After a password that was good Git writes the line again, its own way (the port
# as %3a), and takes it away after one that was not: a file of Git's own would end
# with two tokens for a repository, the old one first, or with none after one refusal.
hub_new; echo '{}' > "${TMP}/cfg/apps.json"; server "${CONNECTED/hub.example.com/hub.example.com:8443}"; PORT=https://hub.example.com:8443/git/acme/shop.git
G 'app_create --custom --user=port --domain=port.example.com --repository="$1" --php=8.4 --no-db' "$PORT" >/dev/null
G 'git_refresh_app port; _git_ls_remote port "$1" main; git_refresh_app port' "$PORT" >/dev/null
[[ "$(wc -l < "$F/home/port/.cipi/git-credentials")" == 1 && "$(cred port "$PORT")" == "$(H tokens '.[0].token' | tr -d '"')" && "$(H tokens length)" == 1 ]] && pass "on a port of its own, read and refreshed again and again: one line, the token that works" || fail "port: $(sed 's/hub_dep_//' "$F/home/port/.cipi/git-credentials") / $(H tokens .)"
kept=$(H tokens .); echo '[]' > "$HUB/tokens.json"
out=$(G '_git_ls_remote port "$1" main || echo "$GIT_ACCESS_ERROR"' "$PORT"); grep -q 'Authentication failed' <<< "$out" || fail "refused, message: ${out}"
echo "$kept" > "$HUB/tokens.json"; G '_git_ls_remote port "$1" main' "$PORT" >/dev/null && pass "refused once (a Hub put back from a backup): the app still has its token, and the error says what it was" || fail "the token was taken away: ${out}"
server "$CONNECTED"

echo "--- another repository, and the end of the app"
hub_new; echo '{}' > "${TMP}/cfg/apps.json"
G 'app_create --custom --user=mover --domain=mover.example.com --repository="$1" --php=8.4 --no-db' "$REPO" >/dev/null
echo 'https://me:hub_dep_Mine@hub.example.com/git/acme/lib.git' >> "$F/home/mover/.cipi/git-credentials"
G 'mkdir -p "$1/home/mover/.deployer"; echo "set('"'repository', 'x'"');" > "$1/home/mover/.deployer/deploy.php"; app_edit mover --repository=https://hub.example.com/git/acme/blog.git' "$F" >/dev/null
[[ "$(H tokens '[.[] | .repo]')" == '["acme/blog"]' && "$(H webhooks '[.[] | .repo]')" == '["acme/blog"]' && -z "$(cred mover "$REPO")" && -n "$(cred mover https://hub.example.com/git/acme/blog.git)" ]] && pass "app edit --repository: token and webhook move with it" || fail "edit: $(H tokens .) $(cat "$F/home/mover/.cipi/git-credentials")"
[[ "$(cred mover https://hub.example.com/git/acme/lib.git)" == hub_dep_Mine ]] && pass "a line somebody added for a private package stays" || fail "own line lost"
G 'git_cleanup_repo mover https://hub.example.com/git/acme/blog.git' >/dev/null
[[ "$(H tokens length)" == 0 && "$(H webhooks length)" == 0 ]] && pass "app delete: both are off Hub" || fail "cleanup: $(H tokens .)"

echo "--- by hand: no token of Hub's on the server"
hub_new; server '{"hub_url":"https://hub.example.com","server_domain":"hooks.example"}'; echo '{}' > "${TMP}/cfg/apps.json"
out=$(G 'app_create --custom --user=hand --domain=hand.example.com --repository="$1" --php=8.4 --no-db' "$REPO")
grep -q 'the app has no deploy token yet' <<< "$out" && grep -q 'cipi git hub-deploy-token hand <token>' <<< "$out" && grep -q 'https://webhooks.hooks.example/hand' <<< "$out" && ! grep -q 'ssh-ed25519' <<< "$out" && pass "app create says where the token goes, and the webhook; not the SSH key, which opens nothing there" || fail "by hand, create: ${out}"
echo '[{"id":1,"repo":"acme/shop","name":"x","token":"hub_dep_Hand"},{"id":2,"repo":"acme/blog","name":"y","token":"hub_dep_Blog"}]' > "$HUB/tokens.json"
out=$(G 'git_command hub-deploy-token hand hub_dep_Hand'); [[ "$(cred hand "$REPO")" == hub_dep_Hand ]] && grep -q "Repository reachable — branch 'main' found" <<< "$out" && grep -q 'cipi app webhook show hand' <<< "$out" && pass "hub-deploy-token: the app reads its repository" || fail "by hand: ${out}"
out=$(G 'git_command hub-deploy-token hand hub_dep_Blog || echo "rc=$?"'); [[ "$(cred hand "$REPO")" == hub_dep_Hand ]] && grep -q 'cannot read its repository with this token' <<< "$out" && grep -q 'Nothing changed' <<< "$out" && pass "the token of another repository: refused, the one that works stays" || fail "wrong token: ${out}"
out=$(for bad in hub_pat_good ghp_x ''; do G 'git_command hub-deploy-token hand "$1"' "$bad"; done); [[ "$(grep -c 'Not a deploy token\|Usage' <<< "$out")" == 3 && "$(cred hand "$REPO")" == hub_dep_Hand ]] && pass "a token that is not a deploy token is refused" || fail "accepted: ${out}"
G 'app_set hand repository git@github.com:acme/shop.git' >/dev/null; out=$(G 'git_command hub-deploy-token hand hub_dep_Hand'); grep -q "is not on Hub: 'git@github.com:acme/shop.git'" <<< "$out" && pass "nor an app whose repository is elsewhere" || fail "elsewhere: ${out}"
G 'app_set hand repository "$1"' "$REPO" >/dev/null
server '{}'; out=$(G 'git_verify_repo_access hand https://hub.other.example/git/acme/shop.git main || true'); grep -q 'If that is a Hub: cipi git hub-url https://hub.other.example && cipi git hub-token <token> && cipi git refresh hand' <<< "$out" && pass "an address shaped like Hub's, on a server that knows no Hub: what to type" || fail "tip: ${out}"
server "$CONNECTED"; out=$(G 'git_verify_repo_access hand https://hub.example.com/git/acme/shop main || true'); grep -q 'ends in .git: cipi app edit hand --repository=https://hub.example.com/git/acme/shop.git' <<< "$out" && pass "an address without .git: said" || fail "no .git: ${out}"

echo "--- the deploy key, which is not what reads Hub"
hub_new; echo '{}' > "${TMP}/cfg/apps.json"
G 'app_create --custom --user=keys --domain=keys.example.com --repository="$1" --php=8.4 --no-db' "$REPO" >/dev/null
DK='source "$CIPI_LIB/deploy.sh"; source "$CIPI_LIB/deploy-key.sh"; '
[[ "$(G "${DK}"'_dk_json keys | jq -c "[.needed, .registered, .key_id, .reads_with, .provider, .where]"')" == '[false,false,null,"token","hub",[]]' ]] && pass "--json: not needed on the repository, which is read with a token" || fail "dk json: $(G "${DK}"'_dk_json keys')"
out=$(G "${DK}"'app_deploy_key_cmd keys'); grep -q "read with a deploy token of the app's own" <<< "$out" && ! grep -q 'Add it to the repository' <<< "$out" && pass "cipi app deploy-key says so" || fail "dk show: ${out}"
old=$(cat "$F/home/keys/.ssh/id_ed25519.pub"); t=$(cred keys "$REPO"); id=$(J .keys.git_deploy_key_id)
out=$(G "${DK}"'app_deploy_key_cmd keys --regenerate --yes')
[[ "$(cat "$F/home/keys/.ssh/id_ed25519.pub")" != "$old" && "$(cred keys "$REPO")" == "$t" && "$(J .keys.git_deploy_key_id)" == "$id" && "$(H tokens length)" == 1 ]] && ! grep -q 'deploys.*fail' <<< "$out" && pass "--regenerate: a new key for this server, the token as it was" || fail "dk regenerate: ${out}"

echo "--- cipi sync"
mkdir -p "${TMP}/ad" "$F/home/moved"; cp "$F/home/keys/.cipi/git-credentials" "${TMP}/ad/"
G 'source "$CIPI_LIB/sync.sh"; _sync_git_credentials moved "$1"' "${TMP}/ad" >/dev/null
[[ "$(cred moved "$REPO")" == "$t" && "$(stat -c %a "$F/home/moved/.cipi/git-credentials")" == 600 ]] && pass "the token goes with the app, as its SSH keys do" || fail "sync"
echo 'https://cipi:hub_dep_Here@hub.example.com/git/acme/shop.git' > "$F/home/moved/.cipi/git-credentials"
G 'source "$CIPI_LIB/sync.sh"; _sync_git_credentials moved "$1"' "${TMP}/ad" >/dev/null; [[ "$(cred moved "$REPO")" == hub_dep_Here ]] && pass "one the new server has asked Hub for is left alone" || fail "sync overwrote"
grep -q '_sync_export_copy "$app" "/home/${app}/.cipi/git-credentials"' "${ROOT}/lib/sync.sh" && [[ "$(grep -c '_sync_git_credentials "$app" "$ad"' "${ROOT}/lib/sync.sh")" == 2 ]] && pass "in the archive, and read by both ways an app comes in" || fail "sync wiring"

echo "--- a push from Hub"
cat > "${TMP}/push.php" <<'EOF'
<?php
[, $receiver, $home, $event, $hub] = $argv;
$body = $event === 'ping' ? '{"zen":"x"}' : '{"ref":"refs/heads/main","after":"c0ffeec0ffeec0ffee","pusher":{"name":"Sara"}}';
$code = str_replace(["'/home/'", "'php://input'"], [var_export($home . '/', true), var_export('data://text/plain;base64,' . base64_encode($body), true)], file_get_contents($receiver));
$_SERVER = ['REQUEST_METHOD' => 'POST', 'CIPI_APP' => 'pushed', 'REMOTE_ADDR' => '203.0.113.50', 'HTTP_X_GITHUB_EVENT' => $event, 'HTTP_X_GITHUB_DELIVERY' => 'd-1',
    'HTTP_X_HUB_SIGNATURE_256' => 'sha256=' . hash_hmac('sha256', $body, 'secret-of-the-app')] + ($hub === 'hub' ? ['HTTP_X_HUB_EVENT' => $event] : []);
file_put_contents($receiver . '.run.php', $code);
require $receiver . '.run.php';
EOF
cp "${ROOT}/lib/cipi-webhook.php" "${TMP}/rx.php"; mkdir -p "$F/home/pushed/.cipi"; echo '{"token":"secret-of-the-app","branch":"main","auto":true}' > "$F/home/pushed/.cipi/webhook.json"
push() { php "${TMP}/push.php" "${TMP}/rx.php" "$F/home" "$1" "$2" 2>&1; }
[[ "$(push ping hub)" == '{"message":"pong"}' && ! -e "$F/home/pushed/.deploy-trigger" ]] && pass "its test call: pong, no deploy" || fail "ping: $(push ping hub)"
push push hub >/dev/null; grep -q '"\?source"\?[=:] *"\?hub' "$F/home/pushed/.deploy-trigger" 2>/dev/null && grep -q Sara "$F/home/pushed/.deploy-trigger" && pass "a push: a deploy, and the log says it came from hub" || fail "push: $(cat "$F/home/pushed/.deploy-trigger" 2>&1)"
push push github >/dev/null; grep -q '"\?source"\?[=:] *"\?github' "$F/home/pushed/.deploy-trigger" && pass "GitHub's is still github" || fail "github push"
grep -q 'github|gitlab|gitea|bitbucket|azure|hub|webhook)' "${ROOT}/lib/cipi-app-deploy.sh" && pass "cipi app webhook auto off holds a push from hub too" || fail "wrapper"

echo "--- help, completion, the panel"
help=$(sed -n '/^        git|github|gitlab|hub/,/;;/p' "${ROOT}/cipi"); compl=$(sed -n '/^        git)/,/^        sync)/p' "${ROOT}/lib/completion.sh")
for c in hub-url hub-token hub-deploy-token remove-hub; do
    grep -q "cipi git ${c}" <<< "$help" || fail "help without ${c}"; grep -q "[ \"]${c}[ \"]" <<< "$compl" || fail "completion without ${c}"; grep -qE "^ +${c}\)" "${ROOT}/lib/git.sh" || fail "no command ${c}"
done; pass "the four commands are in the help and in the completion"
! grep -q 'cipi git' "${ROOT}/lib/cipi-api-sudoers.sh" && pass "tokens are given from the shell: the panel cannot run cipi git" || fail "sudoers"
gt=$(sed -n '/^_setup_git_token() {/,/^}/p' "${ROOT}/setup.sh"); grep -q 'cipi git hub-url "$url"' <<< "$gt" && grep -q '5) provider=hub' <<< "$gt" && pass "setup.sh offers it" || fail "setup.sh"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
