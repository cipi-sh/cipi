#!/bin/bash
# $EDITOR: cipi app env, cipi auth edit and cipi nginx edit open the editor it
# names, and nano when it is not set or not on the server.
#  - sudo drops the variable: /etc/sudoers.d/cipi-sudo keeps it, for the cipi
#    user alone (migration 6.3.0 for a server from before: verify-no-database-server.sh);
#  - it runs as the user whose file it is — the app's, or, for cipi nginx edit,
#    the one who typed the command — and never as root.
# No root, no network: sudo is a stub that writes down as whom.
# Run from repo root: bash tests/verify-editor.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== The editor ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "${TMP:?}"' EXIT
B="${TMP}/bin"; mkdir -p "$B" "${TMP}/cfg" "${TMP}/home/shop/shared" "${TMP}/lib"
stub() { printf '%s\n' '#!/bin/bash' "$2" > "${B}/$1"; chmod +x "${B}/$1"; }
stub nano 'echo "nano $*" >> "$LOG"'
stub myed 'echo "myed $*" >> "$LOG"; [[ -z "${ADD:-}" ]] || echo "$ADD" >> "${!#}"; exit "${RC:-0}"'
cp -R "$LIB/." "${TMP}/lib/"
grep -rlE '/home/' "${TMP}/lib" --include='*.sh' | xargs sed -i -E "s#(^|[^A-Za-z0-9_.}/-])/home/#\1${TMP}/home/#g"
echo '{"shop":{"user":"shop","engine":"mariadb"}}' > "${TMP}/cfg/apps.json"; echo '{}' > "${TMP}/cfg/server.json"
export CIPI_LIB="${TMP}/lib" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}" LOG="${TMP}/log"
RUNC=$(cat <<'EOS'
set -euo pipefail
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
source "$CIPI_LIB/common.sh"; source "$CIPI_LIB/app.sh"; source "$CIPI_LIB/nginx.sh"
vault_read() { cat "${CIPI_CONFIG}/$1"; }
vault_write() { cat > "${CIPI_CONFIG}/$1.new"; mv "${CIPI_CONFIG}/$1.new" "${CIPI_CONFIG}/$1"; }
ensure_apps_json_api_access() { :; }; log_action() { :; }; _app_own_check() { :; }
app_as() { echo "as $1: ${*:2:1}" >> "$LOG"; shift; "$@"; }
EOS
)
run() { : > "$LOG"; PATH="${B}:/usr/bin:/bin" bash -c "${RUNC}"$'\n'"$1" 2>&1 < /dev/null; }
echo 'APP_KEY=x' > "${TMP}/home/shop/shared/.env"; E="${TMP}/home/shop/shared/.env"

echo "--- cipi app env"
out=$(EDITOR=myed ADD=NEW=1 run 'app_env shop'); grep -qx "myed ${E}" "$LOG" && grep -qx 'as shop: myed' "$LOG" && grep -qx 'NEW=1' "$E" && [[ "$out" == *".env updated"* ]] && pass "\$EDITOR opens it, as the app's user" || fail "editor: ${out} / $(cat "$LOG")"
out=$(EDITOR='myed -n --x' run 'app_env shop'); grep -qx "myed -n --x ${E}" "$LOG" && pass "…with the options it carries" || fail "options: $(cat "$LOG")"
out=$(env -u EDITOR bash -c 'exit 0'; unset EDITOR; run 'app_env shop'); grep -qx "nano ${E}" "$LOG" && [[ "$out" != *EDITOR* ]] && pass "not set: nano" || fail "unset: ${out} / $(cat "$LOG")"
out=$(EDITOR='' run 'app_env shop'); grep -qx "nano ${E}" "$LOG" && pass "empty: nano" || fail "empty: $(cat "$LOG")"
out=$(EDITOR=emacs-not-here run 'app_env shop'); grep -qx "nano ${E}" "$LOG" && [[ "$out" == *"EDITOR is 'emacs-not-here', which is not on this server: opening nano"* ]] && pass "one that is not on the server: nano, and said" || fail "missing: ${out}"
out=$(EDITOR='$(touch '"${TMP}"'/ran);x' run 'app_env shop'); [[ ! -e "${TMP}/ran" ]] && grep -q '^nano ' "$LOG" && pass "a value that is shell code is not run" || fail "injection: ${out}"
out=$(EDITOR=myed RC=1 run 'app_env shop'); rc=$?; [[ $rc -ne 0 && "$out" == *"myed exited with an error"* && "$out" != *"updated"* ]] && pass "an editor that fails: said, not taken for a save" || fail "rc: ${rc} ${out}"
out=$(EDITOR=myed run 'app_env shop --get=APP_KEY'); [[ "$out" == x ]] && ! grep -q '^myed\|^nano' "$LOG" && pass "with a flag no editor is opened" || fail "get: ${out}"

echo "--- cipi auth edit, cipi nginx edit"
grep -A6 '_app_own_check "$app" "$auth_file"' "${LIB}/app.sh" | grep -q 'app_as "$app" "${CIPI_EDITOR\[@\]}" "$auth_file"' && pass "cipi auth edit: the same" || fail "auth edit"
[[ -z "$(grep -rn 'EDITOR:-nano' "${LIB}" --include='*.sh' | grep -v 'lib/migrations/')" ]] && pass "no command opens an editor in another way" || fail "left: $(grep -rn 'EDITOR:-nano' "${LIB}" --include='*.sh')"
printf '#!/bin/bash\nexit 0\n' > "${B}/id"; printf '#!/bin/bash\nexit 0\n' > "${B}/chown"; chmod +x "${B}/id" "${B}/chown"
cat > "${TMP}/ng" <<'EOS'
_nginx_custom_check() { return 0; }; _nginx_custom_apply() { echo "APPLY $2"; }; nginx_custom_get() { :; }
EOS
body=$(sed -n '/^_nginx_edit_as()/,/^}/p;/^nginx_custom_edit()/,/^}/p' "${LIB}/nginx.sh" | sed 's/"${EUID:-$(id -u)}"/0/; s/\[\[ -t 0 && -t 1 \]\]/true/')
out=$(EDITOR=myed ADD='client_max_body_size 9m;' SUDO_USER=cipi run "$(cat "${TMP}/ng")"$'\n'"$body"$'\n''nginx_custom_edit shop')
grep -qx 'as cipi: myed' "$LOG" && grep -qx 'as cipi: cat' "$LOG" && [[ "$out" == *"client_max_body_size 9m;"* ]] && pass "cipi nginx edit: as the one who typed it, and read back as them — not as root" || fail "nginx edit: ${out} / $(cat "$LOG")"

echo "--- through sudo"
f=$(sed -n "/cat > \/etc\/sudoers.d\/cipi-sudo <<'SUDOEOF'/,/^SUDOEOF/p" "${ROOT}/setup.sh" | sed '1d;$d')
grep -qx 'Defaults:cipi env_keep += "SSH_USER_AUTH SSH_CLIENT SSH_CONNECTION EDITOR"' <<< "$f" && pass "setup.sh: sudo keeps EDITOR for the cipi user" || fail "setup sudoers: ${f}"
if command -v visudo >/dev/null 2>&1; then printf '%s\n' "$f" > "${TMP}/s"; visudo -cf "${TMP}/s" >/dev/null 2>&1 && pass "…and visudo takes the file" || fail "visudo: $(visudo -cf "${TMP}/s" 2>&1)"; fi
[[ -z "$(grep -rn 'env_keep.*EDITOR' "${LIB}" "${ROOT}/setup.sh" | grep -v 'Defaults:cipi\|lib/migrations/6.3.0.sh')" ]] && pass "…for nobody else" || fail "env_keep elsewhere"
p=$(sed -n '/cipi-env.sh/,/^ENVEOF\|^EOF/p' "${ROOT}/setup.sh" | grep '^export \(EDITOR\|VISUAL\)=')
[[ "$(EDITOR=vim bash -c "unset VISUAL; $p"$'\necho "$EDITOR $VISUAL"')" == "vim vim" && "$(bash -c "unset EDITOR VISUAL; $p"$'\necho "$EDITOR $VISUAL"')" == "nano nano" ]] && pass "the login profile sets nano only where nothing is set" || fail "profile: ${p}"
grep -q 'Edit .env (\\$EDITOR, or nano)' "${ROOT}/cipi" && pass "the help says it" || fail "help"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
