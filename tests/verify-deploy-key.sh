#!/bin/bash
# Cipi 5.34.0 — the deploy key of an app: `cipi app deploy-key <app>` shows it
# (--json, --raw), `--regenerate` replaces it.
#  - show: the key the repository reads (id_ed25519.pub; id_rsa.pub on
#    CodeCommit), its fingerprint, whether Cipi put it on the forge, and where
#    it goes when it did not. The same from `cipi app <app> deploy-key` and
#    `cipi deploy <app> --key`.
#  - regenerate with a token: the new key goes on the forge first — refused,
#    nothing changes (key, authorized_keys, apps.json, no stray files) —
#    then takes the old one's place, authorized_keys swaps the line (other
#    lines kept), the old key is taken off the forge by its saved ID and by
#    its key, the new ID is saved, the repository is read with the new key.
#  - regenerate without a token: made all the same (asked on a terminal,
#    declined = unchanged); the saved ID, the old key's, is dropped.
#  - a deploy running: refused. --json: the answer alone on standard output.
#  - _git_rotate_local_key (cipi git refresh --rotate-keys) still swaps the line.
# The checks with real app users (useradd, sudo -u) are root only.
# Run from repo root: bash tests/verify-deploy-key.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi app deploy-key ==="

for f in deploy-key.sh app.sh deploy.sh git.sh completion.sh cipi-api-sudoers.sh preview.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"

grep -q '/usr/local/bin/cipi app deploy-key \*, \\' "${LIB}/cipi-api-sudoers.sh" \
    && pass "the panel may run it (sudoers)" || fail "sudoers: no app deploy-key"
grep -q 'deploy-config deploy-key reset-password' "${LIB}/completion.sh" && grep -q 'deploy-key) sub="--regenerate --manual --yes --json --raw"' "${LIB}/completion.sh" \
    && pass "completion: deploy-key and its flags" || fail "completion"
grep -q '"cipi app deploy-key <app>"' "${ROOT}/cipi" && grep -q '"cipi app deploy-key <app> --regenerate"' "${ROOT}/cipi" \
    && pass "cipi help app: both forms" || fail "help"
grep -q 'cipi app deploy-key ${app}' "${LIB}/deploy.sh" && grep -q 'cipi app deploy-key ${name}' "${LIB}/preview.sh" \
    && grep -q 'cipi app deploy-key ${app} shows it' "${LIB}/git.sh" && ! grep -rqF 'cipi deploy ${app} --key' "${LIB}" \
    && pass "the hints name the new command" || fail "hints still say cipi deploy --key"

for t in jq ssh-keygen sudo useradd; do
    command -v "$t" >/dev/null 2>&1 || { pass "(no ${t}: the checks with real app users are not run)"; echo ""; echo "=== ${PASS} passed, ${FAIL} failed ==="; [[ $FAIL -eq 0 ]]; exit; }
done
if [[ $EUID -ne 0 ]]; then
    pass "(not root: the checks with real app users are not run)"
    echo ""; echo "=== ${PASS} passed, ${FAIL} failed ==="; [[ $FAIL -eq 0 ]]; exit
fi

USERS=()
mkapp() {   # <name> — an app user as Cipi makes it, with its key in authorized_keys and one more line
    useradd -M -d "/home/$1" -s /usr/sbin/nologin "$1" >/dev/null 2>&1 || return 1
    USERS+=("$1")
    mkdir -p "/home/$1/.ssh"; chown -R "$1:$1" "/home/$1"; chmod 750 "/home/$1"; chmod 700 "/home/$1/.ssh"
    sudo -u "$1" ssh-keygen -t ed25519 -C "$1@cipi" -f "/home/$1/.ssh/id_ed25519" -N "" -q
    { cat "/home/$1/.ssh/id_ed25519.pub"; echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOTHERKEYOTHERKEYOTHERKEYOTHERKEYOTHERKEY0 cipi@other"; } \
        | sudo -u "$1" tee "/home/$1/.ssh/authorized_keys" >/dev/null
    chmod 600 "/home/$1/.ssh/authorized_keys"
}
cleanup() { local u; for u in "${USERS[@]}"; do userdel "$u" >/dev/null 2>&1 || true; rm -rf "/home/${u:?}"; done; rm -rf "${TMP:?}"; }
trap cleanup EXIT
if ! { mkapp tdkshop && mkapp tdkblog && mkapp tdkpub && mkapp tdkcc && mkapp tdkrun && mkapp tdkcli; }; then
    pass "(useradd refused here: the checks with real app users are skipped)"
    echo ""; echo "=== ${PASS} passed, ${FAIL} failed ==="; [[ $FAIL -eq 0 ]]; exit
fi
sudo -u tdkcc ssh-keygen -t rsa -b 2048 -C "tdkcc@cipi-codecommit" -f /home/tdkcc/.ssh/id_rsa -N "" -q

mkdir -p "${TMP}/cfg" "${TMP}/log"
: > "${TMP}/cfg/apps.json"
blob() { awk '{print $1, $2}' "$1"; }
# The forge: one line per key, "<id> <type> <key>". shop's key is on it as 100.
printf '100 %s\n' "$(blob /home/tdkshop/.ssh/id_ed25519.pub)" > "${TMP}/forge"
printf '700 %s\n' "$(blob /home/tdkcc/.ssh/id_rsa.pub)" >> "${TMP}/forge"
cat > "${TMP}/apps.json" <<'JSON'
{
 "tdkshop": {"repository": "git@github.com:acme/shop.git", "branch": "main", "domain": "shop.test", "git_provider": "github", "git_deploy_key_id": 100},
 "tdkblog": {"repository": "git@github.com:acme/blog.git", "branch": "main", "domain": "blog.test", "git_provider": "github", "git_deploy_key_id": 200},
 "tdkpub":  {"repository": "https://github.com/someone/oss.git", "branch": "main", "domain": "pub.test", "git_public": "true"},
 "tdkcc":   {"repository": "ssh://git-codecommit.eu-west-1.amazonaws.com/v1/repos/cc", "branch": "main", "domain": "cc.test", "git_provider": "codecommit", "git_deploy_key_id": "APKA700"},
 "tdkrun":  {"repository": "git@git.example.com:acme/run.git", "branch": "main", "domain": "run.test"},
 "tdkcli":  {"custom": "true", "domain": "cli.test"}
}
JSON
echo '{"github_token":"ghp_x","codecommit_access_key":"AK","codecommit_secret_key":"SK","codecommit_iam_user":"u"}' > "${TMP}/server.json"

cat > "${TMP}/h.sh" <<EOH
export CIPI_LIB="${LIB}" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
set -euo pipefail
vault_read() { cat "${TMP}/\$1"; }
vault_write() { local t; t=\$(cat); [[ -n "\$t" ]] && printf '%s\n' "\$t" > "${TMP}/\$1"; }
ensure_apps_json_api_access() { :; }
log_action() { echo "\$*" >> "${TMP}/actions.log"; }
cipi_notify() { printf '%s|%s\n' "\$1" "\$3" >> "${TMP}/notify.log"; }
_deploy_live_pids() { [[ -f "${TMP}/live.\$1" ]] && printf '4242\tdep\n'; return 0; }
source "${LIB}/git.sh"
_git_add_deploy_key() {
    if [[ -f "${TMP}/forge.refuse" ]]; then echo "[ERROR] GitHub deploy key on acme/shop: HTTP 401 Bad credentials"; return 1; fi
    local id=\$(( \$(cat "${TMP}/forge.seq" 2>/dev/null || echo 900) + 1 )); echo "\$id" > "${TMP}/forge.seq"; printf '%s %s\n' "\$id" "\$(awk '{print \$1, \$2}' <<< "\$4")" >> "${TMP}/forge"
    echo "\$id"
}
_git_remove_deploy_key() { echo "remove \$3" >> "${TMP}/forge.calls"; sed -i "/^\$3 /d" "${TMP}/forge"; }
_git_find_deploy_key_id() { local b; b=\$(awk '{print \$1, \$2}' <<< "\$3"); awk -v b="\$b" '{ k = \$2 " " \$3 } k == b { print \$1; exit }' "${TMP}/forge"; }
_git_ls_remote() { echo "ls-remote \$1 \$2 \$3" >> "${TMP}/forge.calls"; return 0; }
source "${LIB}/deploy-key.sh"
source "${LIB}/app.sh" 2>/dev/null
EOH
H() { bash -c "source '${TMP}/h.sh'; $1" 2>&1 < /dev/null; }
HO() { bash -c "source '${TMP}/h.sh'; $1" 2>/dev/null < /dev/null; }   # standard output only
id_of() { jq -r --arg a "$1" '.[$a].git_deploy_key_id // empty' "${TMP}/apps.json"; }
stray() { ls -A "/home/$1/.ssh" | grep -c 'cipi-new\|authorized_keys\.' || true; }

echo "--- show"
SHOP_PUB=$(cat /home/tdkshop/.ssh/id_ed25519.pub)
out=$(H 'app_deploy_key_cmd tdkshop'); rc=$?
fp=$(ssh-keygen -lf /home/tdkshop/.ssh/id_ed25519.pub | awk '{print $2}')
[[ $rc -eq 0 ]] && grep -qxF "$SHOP_PUB" <<< "$out" && grep -qF "$fp" <<< "$out" && grep -q 'added by Cipi ✓' <<< "$out" && grep -q 'ID 100' <<< "$out" \
    && pass "the key alone on its line, its fingerprint, on GitHub by Cipi (ID 100)" || fail "show: rc=${rc} ${out}"
out=$(HO 'app_deploy_key_cmd tdkshop --json')
jq -e --arg p "$SHOP_PUB" --arg f "$fp" '.app == "tdkshop" and .public_key == $p and .fingerprint == $f and .type == "ed25519"
    and .registered and .key_id == "100" and .provider == "github" and .needed and .token and .title == "cipi:tdkshop" and .branch == "main"' <<< "$out" >/dev/null \
    && pass "--json: key, fingerprint, type, provider, registered, ID" || fail "json: ${out}"
[[ "$(HO 'app_deploy_key_cmd tdkshop --raw')" == "$SHOP_PUB" ]] && pass "--raw: the key and nothing else" || fail "raw"
[[ "$(HO 'app_command tdkshop deploy-key --raw')" == "$SHOP_PUB" ]] && pass "cipi app <app> deploy-key: the same command" || fail "app-first form"
[[ "$(HO 'app_command deploy-key tdkshop --raw')" == "$SHOP_PUB" ]] && pass "cipi app deploy-key <app>: through the dispatcher" || fail "dispatcher"
out=$(H 'source "${CIPI_LIB}/deploy.sh"; _deploy_key tdkshop')
grep -qxF "$SHOP_PUB" <<< "$out" && pass "cipi deploy <app> --key shows the same" || fail "deploy --key: ${out}"
out=$(H 'app_deploy_key_cmd tdkrun')
grep -q 'Add it to the repository, read access only' <<< "$out" && grep -q 'Gitea:' <<< "$out" && grep -q -- '--trust-host=<host\[:port\]>' <<< "$out" \
    && pass "a git host Cipi has no API for: where it goes on each, and --trust-host" || fail "unknown host: ${out}"
out=$(H 'app_deploy_key_cmd tdkpub')
grep -q 'public and not yours' <<< "$out" && ! grep -q 'Add it to the repository' <<< "$out" && [[ "$(HO 'app_deploy_key_cmd tdkpub --json' | jq -r '.needed')" == "false" ]] \
    && pass "a public repository: no key needed on it" || fail "public: ${out}"
out=$(H 'app_deploy_key_cmd tdkcli')
grep -q 'none — the key reads no repository' <<< "$out" && pass "no repository: said so" || fail "no repo: ${out}"
out=$(HO 'app_deploy_key_cmd tdkcc --json')
jq -e --arg p "$(cat /home/tdkcc/.ssh/id_rsa.pub)" '.public_key == $p and .type == "rsa" and .provider == "codecommit"' <<< "$out" >/dev/null \
    && pass "CodeCommit: the RSA key, the one IAM has" || fail "codecommit show: ${out}"
out=$(H 'app_deploy_key_cmd'); rc=$?
[[ $rc -ne 0 ]] && grep -q 'Usage: cipi app deploy-key <app>' <<< "$out" && pass "no app: the usage" || fail "usage: ${out}"
out=$(H 'app_deploy_key_cmd nope'); rc=$?
[[ $rc -ne 0 ]] && grep -q "App 'nope' not found" <<< "$out" && pass "an app that does not exist: refused" || fail "unknown app: ${out}"
out=$(H 'app_deploy_key_cmd tdkshop rotate'); rc=$?
[[ $rc -ne 0 ]] && grep -q 'Unknown: rotate' <<< "$out" && pass "an unknown word: refused, nothing done" || fail "unknown word: ${out}"

echo "--- regenerate, the forge refuses"
touch "${TMP}/forge.refuse"; cp /home/tdkshop/.ssh/authorized_keys "${TMP}/ak.before"
out=$(H 'app_deploy_key_cmd tdkshop --regenerate'); rc=$?
[[ $rc -ne 0 && "$(cat /home/tdkshop/.ssh/id_ed25519.pub)" == "$SHOP_PUB" ]] && grep -q 'Nothing changed' <<< "$out" && grep -q 'HTTP 401 Bad credentials' <<< "$out" \
    && pass "refused: exit 1, the forge's reason, the key unchanged" || fail "refuse: rc=${rc} ${out}"
cmp -s "${TMP}/ak.before" /home/tdkshop/.ssh/authorized_keys && [[ "$(stray tdkshop)" == 0 && "$(id_of tdkshop)" == 100 ]] \
    && pass "…authorized_keys, apps.json as they were, no new pair left behind" || fail "refuse left: $(ls -A /home/tdkshop/.ssh) id=$(id_of tdkshop)"
rm -f "${TMP}/forge.refuse"

echo "--- regenerate, with a token"
: > "${TMP}/forge.calls"; : > "${TMP}/notify.log"
out=$(bash -c "source '${TMP}/h.sh'; app_deploy_key_cmd tdkshop --regenerate --json" 2>"${TMP}/err" < /dev/null); rc=$?
NEW=$(cat /home/tdkshop/.ssh/id_ed25519.pub); NEWID=$(id_of tdkshop)
[[ $rc -eq 0 && "$NEW" != "$SHOP_PUB" && -n "$NEW" ]] && pass "a new key" || fail "regenerate: rc=${rc} $(cat "${TMP}/err")"
[[ "$(stat -c '%U %a' /home/tdkshop/.ssh/id_ed25519) $(stat -c '%U %a' /home/tdkshop/.ssh/id_ed25519.pub) $(stat -c '%a' /home/tdkshop/.ssh)" == "tdkshop 600 tdkshop 644 700" ]] \
    && pass "…the app user's, 600 and 644, ~/.ssh 700" || fail "modes: $(ls -la /home/tdkshop/.ssh)"
sudo -u tdkshop ssh-keygen -y -f /home/tdkshop/.ssh/id_ed25519 | grep -qF "$(awk '{print $2}' <<< "$NEW")" \
    && pass "…the private key is the public key's pair" || fail "pair mismatch"
ak=/home/tdkshop/.ssh/authorized_keys
grep -qF "$(awk '{print $2}' <<< "$NEW")" "$ak" && ! grep -qF "$(awk '{print $2}' <<< "$SHOP_PUB")" "$ak" && grep -q 'cipi@other' "$ak" && [[ "$(wc -l < "$ak")" == 2 ]] \
    && pass "authorized_keys: the new line in, the old one out, the other kept" || fail "authorized_keys: $(cat "$ak")"
! grep -q '^100 ' "${TMP}/forge" && grep -q "^${NEWID} $(blob /home/tdkshop/.ssh/id_ed25519.pub)\$" "${TMP}/forge" && [[ "$NEWID" != 100 ]] \
    && pass "the forge: the new key (ID ${NEWID}) saved, the old one (100) removed" || fail "forge: $(cat "${TMP}/forge") id=${NEWID}"
[[ "$(stray tdkshop)" == 0 ]] && grep -q 'ls-remote tdkshop git@github.com:acme/shop.git main' "${TMP}/forge.calls" \
    && pass "no stray files; the repository read with the new key" || fail "stray/ls-remote: $(ls -A /home/tdkshop/.ssh) $(cat "${TMP}/forge.calls")"
jq -e --arg p "$NEW" --arg old "$(ssh-keygen -lf - <<< "$SHOP_PUB" | awk '{print $2}')" --arg id "$NEWID" \
    '.regenerated and .registered and .previous_removed and .public_key == $p and .previous_fingerprint == $old
     and .repository_access == "ok" and .key_id == $id' <<< "$out" >/dev/null \
    && pass "--json: the answer alone on standard output (regenerated, registered, old one removed, read ok)" || fail "json out: ${out}"
grep -q 'New key in place' "${TMP}/err" && pass "…the steps on standard error" || fail "stderr: $(cat "${TMP}/err")"
grep -q '^DEPLOY KEY REGENERATED: tdkshop provider=github registered=true old=SHA256:' "${TMP}/actions.log" && grep -q 'deploy key regenerated: tdkshop.*|git_configure$' "${TMP}/notify.log" \
    && pass "logged, and notified (git_configure)" || fail "log/notify: $(cat "${TMP}/actions.log" "${TMP}/notify.log")"

echo "--- regenerate, the saved ID stale: the old key found by the key itself"
# The key is on the forge as 555 (added again by hand), apps.json still says the ID it had.
PREVID=$(id_of tdkshop)
sed -i "s/^${PREVID} /555 /" "${TMP}/forge"
: > "${TMP}/forge.calls"
out=$(H 'app_deploy_key_cmd tdkshop --regenerate'); rc=$?
[[ $rc -eq 0 ]] && ! grep -q '^555 ' "${TMP}/forge" && grep -q "^remove ${PREVID}\$" "${TMP}/forge.calls" && grep -q '^remove 555$' "${TMP}/forge.calls" \
    && [[ "$(grep -c . "${TMP}/forge")" == 2 ]] \
    && pass "the old key taken off the forge by its saved ID and under the ID the forge has it" || fail "stale id: $(cat "${TMP}/forge" "${TMP}/forge.calls") ${out}"
grep -qF "$(cat /home/tdkshop/.ssh/id_ed25519.pub)" <<< "$out" && grep -q '(was SHA256:' <<< "$out" \
    && pass "the new key shown, with the old fingerprint" || fail "human out: ${out}"

echo "--- regenerate, no token"
echo '{}' > "${TMP}/server.json"
BLOG=$(cat /home/tdkblog/.ssh/id_ed25519.pub); : > "${TMP}/forge.calls"
out=$(H 'app_deploy_key_cmd tdkblog --regenerate'); rc=$?
[[ $rc -eq 0 && "$(cat /home/tdkblog/.ssh/id_ed25519.pub)" != "$BLOG" ]] && grep -q 'No GitHub token is saved' <<< "$out" \
    && grep -q 'Add it to the repository' <<< "$out" && grep -q 'Then remove the old key' <<< "$out" \
    && pass "no terminal: made all the same; where to add it, which to remove" || fail "no token: rc=${rc} ${out}"
[[ -z "$(id_of tdkblog)" && ! -s "${TMP}/forge.calls" ]] && [[ "$(jq -r '.tdkblog.git_provider' "${TMP}/apps.json")" == github ]] \
    && pass "…the forge untouched, the old key's ID dropped (the provider kept)" || fail "no token state: id=$(id_of tdkblog) calls=$(cat "${TMP}/forge.calls")"
[[ "$(HO 'app_deploy_key_cmd tdkblog --json' | jq -r '.registered')" == "false" ]] && pass "…and shown as not on the repository" || fail "registered after manual"

# On a terminal: asked; no = unchanged, --yes = not asked.
cat > "${TMP}/ptyrun.py" <<'PY'
import os, pty, sys, subprocess, select, time
m, s = pty.openpty()
p = subprocess.Popen(sys.argv[2:], stdin=s, stdout=s, stderr=s, close_fds=True)
os.close(s); time.sleep(0.5); os.write(m, sys.argv[1].encode()); out = b''
end = time.time() + 30
while time.time() < end:
    r, _, _ = select.select([m], [], [], 0.2)
    if r:
        try: d = os.read(m, 4096)
        except OSError: break
        if not d: break
        out += d
    elif p.poll() is not None: break
p.wait(); sys.stdout.write(out.decode('utf-8', 'replace').replace('\r', '')); sys.exit(p.returncode)
PY
if command -v python3 >/dev/null 2>&1; then
    BLOG=$(cat /home/tdkblog/.ssh/id_ed25519.pub)
    out=$(python3 "${TMP}/ptyrun.py" $'n\n' bash -c "source '${TMP}/h.sh'; app_deploy_key_cmd tdkblog --regenerate"); rc=$?
    [[ $rc -eq 0 && "$(cat /home/tdkblog/.ssh/id_ed25519.pub)" == "$BLOG" ]] && grep -q "Regenerate the deploy key of 'tdkblog'?" <<< "$out" && grep -q 'Cancelled' <<< "$out" \
        && pass "a terminal: asked; no = the key unchanged" || fail "tty no: rc=${rc} ${out}"
    out=$(python3 "${TMP}/ptyrun.py" '' bash -c "source '${TMP}/h.sh'; app_deploy_key_cmd tdkblog --regenerate --yes"); rc=$?
    [[ $rc -eq 0 && "$(cat /home/tdkblog/.ssh/id_ed25519.pub)" != "$BLOG" ]] && ! grep -q 'Regenerate the deploy key' <<< "$out" \
        && pass "a terminal and --yes: not asked" || fail "tty yes: rc=${rc} ${out}"
fi

echo "--- regenerate, a token that cannot manage the repository (5.34.0: it was the end of the command)"
echo '{"github_token":"ghp_x"}' > "${TMP}/server.json"
H 'app_deploy_key_cmd tdkshop --regenerate' >/dev/null   # on the forge, with its ID saved
touch "${TMP}/forge.refuse"; : > "${TMP}/forge.calls"
S0=$(cat /home/tdkshop/.ssh/id_ed25519.pub); ID0=$(id_of tdkshop)
out=$(H 'app_deploy_key_cmd tdkshop --regenerate'); rc=$?
[[ $rc -ne 0 && "$(cat /home/tdkshop/.ssh/id_ed25519.pub)" == "$S0" ]] && grep -q -- 'cipi app deploy-key tdkshop --regenerate --manual' <<< "$out" \
    && pass "no terminal: refused as before, and the way on is named (--manual)" || fail "refuse hint: rc=${rc} ${out}"
if command -v python3 >/dev/null 2>&1; then
    out=$(python3 "${TMP}/ptyrun.py" $'n\n' bash -c "source '${TMP}/h.sh'; app_deploy_key_cmd tdkshop --regenerate"); rc=$?
    [[ $rc -ne 0 && "$(cat /home/tdkshop/.ssh/id_ed25519.pub)" == "$S0" && "$(stray tdkshop)" == 0 && "$(id_of tdkshop)" == "$ID0" ]] \
        && grep -q 'Make the new key all the same?' <<< "$out" && grep -q 'Nothing changed' <<< "$out" \
        && pass "a terminal: the refusal shown, then asked; no = nothing changed" || fail "tty refuse no: rc=${rc} ${out}"
    out=$(python3 "${TMP}/ptyrun.py" $'y\n' bash -c "source '${TMP}/h.sh'; app_deploy_key_cmd tdkshop --regenerate"); rc=$?
    S1=$(cat /home/tdkshop/.ssh/id_ed25519.pub)
    [[ $rc -eq 0 && "$S1" != "$S0" && "$(stray tdkshop)" == 0 ]] && grep -q 'HTTP 401 Bad credentials' <<< "$out" \
        && grep -q 'Add it to the repository' <<< "$out" && grep -q 'Then remove the old key' <<< "$out" && grep -q 'cipi git refresh tdkshop' <<< "$out" \
        && pass "…yes = the new key made all the same: where to add it, which to remove" || fail "tty refuse yes: rc=${rc} ${out}"
    grep -qF "$(blob /home/tdkshop/.ssh/id_ed25519.pub)" /home/tdkshop/.ssh/authorized_keys && ! grep -qF "$(awk '{print $2}' <<< "$S0")" /home/tdkshop/.ssh/authorized_keys \
        && [[ -z "$(id_of tdkshop)" ]] && ! grep -q '^remove' "${TMP}/forge.calls" \
        && pass "…authorized_keys swapped, the old key's ID dropped, nothing removed from the forge" || fail "tty refuse yes state: id=$(id_of tdkshop) calls=$(cat "${TMP}/forge.calls")"
fi
rm -f "${TMP}/forge.refuse"
# --manual: the forge is not asked, token or not.
: > "${TMP}/forge.calls"; cp "${TMP}/forge" "${TMP}/forge.before"
jq '.tdkshop.git_deploy_key_id = 555' "${TMP}/apps.json" > "${TMP}/apps.json.n" && mv "${TMP}/apps.json.n" "${TMP}/apps.json"
S0=$(cat /home/tdkshop/.ssh/id_ed25519.pub)
out=$(bash -c "source '${TMP}/h.sh'; app_deploy_key_cmd tdkshop --regenerate --manual --json" 2>"${TMP}/err" < /dev/null); rc=$?
[[ $rc -eq 0 && "$(cat /home/tdkshop/.ssh/id_ed25519.pub)" != "$S0" ]] && cmp -s "${TMP}/forge" "${TMP}/forge.before" && [[ ! -s "${TMP}/forge.calls" && -z "$(id_of tdkshop)" ]] \
    && pass "--manual with a token saved: a new key, the forge not asked, the saved ID dropped" || fail "manual: rc=${rc} ${out} $(cat "${TMP}/err")"
jq -e '.regenerated and .manual and (.registered | not) and .forge_error == null and .token and (.where | length) > 0' <<< "$out" >/dev/null \
    && grep -q -- '--manual: GitHub is not asked' "${TMP}/err" \
    && pass "…--json: manual, not registered, where to add it; the warning on standard error" || fail "manual json: ${out} $(cat "${TMP}/err")"
grep -q 'DEPLOY KEY REGENERATED: tdkshop provider=github registered=false manual=true' "${TMP}/actions.log" \
    && pass "…logged as manual" || fail "manual log: $(tail -2 "${TMP}/actions.log")"
# Back on the forge for the checks that follow.
H 'app_deploy_key_cmd tdkshop --regenerate' >/dev/null; [[ -n "$(id_of tdkshop)" ]] && pass "and with the forge again: registered" || fail "back on the forge"
echo '{}' > "${TMP}/server.json"

# A 404 for a repository the token reads: the token may not manage its keys.
out=$(H '_git_repo_visible() { return 0; }; _git_api_fail github "deploy key" acme/shop 404 "{}"')
grep -q "the saved token reads 'acme/shop' but may not manage its deploy keys" <<< "$out" && grep -q 'Administration: Read and write' <<< "$out" && ! grep -q 'check the repository name' <<< "$out" \
    && pass "HTTP 404 with the repository visible: the token's permissions, not the repository's name" || fail "404 visible: ${out}"
out=$(H '_git_repo_visible() { return 1; }; _git_api_fail github "deploy key" acme/shop 404 "{}"')
grep -q "'acme/shop' is not visible to the saved token" <<< "$out" && pass "HTTP 404 with the repository not visible: as before" || fail "404 hidden: ${out}"

echo "--- regenerate: public repository, no repository, a deploy running"
PUB=$(cat /home/tdkpub/.ssh/id_ed25519.pub)
out=$(H 'app_deploy_key_cmd tdkpub --regenerate'); rc=$?
[[ $rc -eq 0 && "$(cat /home/tdkpub/.ssh/id_ed25519.pub)" != "$PUB" ]] && grep -q 'nothing to change on it' <<< "$out" && ! grep -q 'WARN' <<< "$out" \
    && pass "public repository: a new key here, nothing to do on it, no warning" || fail "public regen: ${out}"
CLI=$(cat /home/tdkcli/.ssh/id_ed25519.pub)
out=$(H 'app_deploy_key_cmd tdkcli --regenerate'); rc=$?
[[ $rc -eq 0 && "$(cat /home/tdkcli/.ssh/id_ed25519.pub)" != "$CLI" ]] && grep -q 'reads no repository' <<< "$out" \
    && pass "no repository: a new key, no question" || fail "cli regen: ${out}"
touch "${TMP}/live.tdkrun"; RUN=$(cat /home/tdkrun/.ssh/id_ed25519.pub)
out=$(H 'app_deploy_key_cmd tdkrun --regenerate --yes'); rc=$?
[[ $rc -ne 0 && "$(cat /home/tdkrun/.ssh/id_ed25519.pub)" == "$RUN" ]] && grep -q "A deploy of 'tdkrun' is running" <<< "$out" \
    && pass "a deploy running: refused, the key unchanged" || fail "running: rc=${rc} ${out}"
rm -f "${TMP}/live.tdkrun"

echo "--- regenerate, CodeCommit"
echo '{"codecommit_access_key":"AK","codecommit_secret_key":"SK","codecommit_iam_user":"u"}' > "${TMP}/server.json"
CC=$(cat /home/tdkcc/.ssh/id_rsa.pub); CCED=$(cat /home/tdkcc/.ssh/id_ed25519.pub)
out=$(H 'app_deploy_key_cmd tdkcc --regenerate'); rc=$?
NEWCC=$(cat /home/tdkcc/.ssh/id_rsa.pub); CCID=$(id_of tdkcc)
[[ $rc -eq 0 && "$NEWCC" != "$CC" && "$(cat /home/tdkcc/.ssh/id_ed25519.pub)" != "$CCED" ]] && [[ "$NEWCC" == ssh-rsa* ]] \
    && pass "both keys new: the RSA one for IAM, the ed25519 one for localhost" || fail "cc: rc=${rc} ${out}"
! grep -q '^700 ' "${TMP}/forge" && grep -q "^${CCID} ssh-rsa " "${TMP}/forge" && grep -q "User ${CCID}" /home/tdkcc/.ssh/config \
    && [[ "$(stat -c %U /home/tdkcc/.ssh/config)" == tdkcc ]] \
    && pass "IAM: the new RSA key in, the old one out; ~/.ssh/config names the new key ID" || fail "cc forge: $(cat "${TMP}/forge") $(cat /home/tdkcc/.ssh/config 2>&1)"

echo "--- cipi git refresh --rotate-keys (the line swap, moved to _git_authorized_keys_swap)"
OLDR=$(cat /home/tdkrun/.ssh/id_ed25519.pub)
newr=$(HO '_git_rotate_local_key tdkrun')
ak=/home/tdkrun/.ssh/authorized_keys
[[ -n "$newr" && "$newr" == "$(cat /home/tdkrun/.ssh/id_ed25519.pub)" ]] && grep -qF "$(awk '{print $2}' <<< "$newr")" "$ak" \
    && ! grep -qF "$(awk '{print $2}' <<< "$OLDR")" "$ak" && grep -q 'cipi@other' "$ak" \
    && pass "the new key printed and in authorized_keys, the old one out, the other kept" || fail "rotate: ${newr} / $(cat "$ak")"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
