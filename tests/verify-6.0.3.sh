#!/bin/bash
# Cipi 6.0.3 regression checks.
#  - The sweep of orphan app users (#653) removes only members of cipi-apps
#    that apps.json no longer lists. A person's account with ~/.ssh/id_ed25519,
#    a home with ~/.deployer and nothing more, a reserved name: left alone.
#  - When apps.json cannot be read or decrypted, or lists no app while
#    cipi-apps still has members, nothing is removed, and it is said and logged.
# The users, their groups, cipi-apps and the removal itself are stubs: no root,
# nothing outside the temp dir is read or changed.
# Run from repo root: bash tests/verify-6.0.3.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Cipi 6.0.3 regression checks ==="

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 6.0.3 "$v" | sort -V | head -1)" == 6.0.3 ]] && pass "version.md >= 6.0.3" || fail "version.md: $v"
grep -q '^## \[6.0.3\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 6.0.3" || fail "CHANGELOG"
bash -n "${LIB}/common.sh" && pass "common.sh parses" || fail "common.sh parse"

echo "--- what counts as an app user"
body=$(awk '/^purge_orphan_app_users\(\)/,/^}/' "${LIB}/common.sh")
[[ -n "$body" ]] && pass "purge_orphan_app_users is in common.sh" || fail "function not found"
grep -q 'CIPI_HOME_ROOT:-/home' <<< "$body" && pass "homes are read from CIPI_HOME_ROOT, /home by default" || fail "home root"
! grep -qE 'id_ed25519|\.deployer|sites-available/\$\{u\}" \]\] && footprint' <<< "$body" \
    && pass "an Ed25519 key, a .deployer folder or a vhost name no longer make an account an app" || fail "old footprints still counted"
grep -q 'grep -Fxq cipi-apps' <<< "$body" && pass "membership of cipi-apps, matched exactly" || fail "cipi-apps match"
grep -q 'purge_orphan_app_users' "${LIB}/self-update.sh" && grep -q 'purge_orphan_app_users' "${LIB}/app.sh" \
    && pass "still swept after self-update and app delete" || fail "callers"

# A small world: users and their groups in $TMP/users ("name group group…"),
# homes under $TMP/home, apps.json in $TMP/cfg. cipi-apps lists its members
# from the same file, as getent does. Sourcing common.sh writes an empty
# apps.json where there is none, as on a server, so "-" ends up as {}.
setup() {   # <apps.json content or "-" for none>
    rm -rf "$TMP/home" "$TMP/cfg" "$TMP/log" "$TMP/removed"
    mkdir -p "$TMP/home" "$TMP/cfg" "$TMP/log"
    [[ "$1" == "-" ]] || printf '%s\n' "$1" > "$TMP/cfg/apps.json"
    : > "$TMP/removed"
    cat > "$TMP/users" <<'EOF'
shop shop cipi-apps
blog blog cipi-apps
oldapp oldapp cipi-apps
alice alice sudo adm
ubuntu ubuntu sudo
cipi cipi sudo cipi-apps
EOF
    local u
    for u in shop blog oldapp alice ubuntu cipi bob; do mkdir -p "$TMP/home/$u"; done
    # A person's account with a key made on the server, as ssh-keygen makes it.
    mkdir -p "$TMP/home/alice/.ssh" "$TMP/home/ubuntu/.ssh" "$TMP/home/bob/.deployer"
    : > "$TMP/home/alice/.ssh/id_ed25519"; : > "$TMP/home/ubuntu/.ssh/id_ed25519"
    # bob: a home with a .deployer folder and no account.
}
H="export CIPI_LIB='${LIB}' CIPI_CONFIG='$TMP/cfg' CIPI_LOG='$TMP/log' CIPI_HOME_ROOT='$TMP/home'; RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=;"
H+=" source '${LIB}/common.sh' 2>/dev/null;"
H+=" id() { local g=''; [[ \"\$1\" == -nG ]] && { g=1; shift; }; local l; l=\$(grep -E \"^\$1( |\$)\" '$TMP/users') || return 1; [[ -n \"\$g\" ]] && echo \"\${l#* }\"; return 0; };"
H+=" getent() { [[ \"\$1 \$2\" == 'group cipi-apps' ]] || return 2; echo \"cipi-apps:x:1001:\$(awk '/ cipi-apps( |\$)/{print \$1}' '$TMP/users' | paste -sd, -)\"; };"
H+=" remove_app_linux_user() { echo \"\$1\" >> '$TMP/removed'; };"
H+=" rm() { :; }; supervisorctl() { :; }; nginx() { :; }; systemctl() { :; };"
sweep() { bash -c "$H purge_orphan_app_users; echo \"rc=\$?\"" 2>&1 < /dev/null; }
removed() { sort "$TMP/removed" | paste -sd' ' -; }

echo "--- a readable apps.json"
setup '{"shop":{"php":"8.5"},"blog":{"php":"8.5"}}'
o=$(sweep)
[[ "$(removed)" == "oldapp" ]] && pass "only the member of cipi-apps that apps.json no longer lists is removed" || fail "removed: $(removed) / $o"
[[ "$(removed)" != *alice* ]] && pass "a person's account with ~/.ssh/id_ed25519 is left alone" || fail "alice removed"
[[ "$(removed)" != *bob* ]] && pass "a home with ~/.deployer and no account is left alone" || fail "bob removed"
[[ "$(removed)" != *ubuntu* && "$(removed)" != *cipi* ]] && pass "cipi and the reserved names are left alone" || fail "reserved removed"
[[ "$o" == *"rc=0"* ]] && pass "returns 0" || fail "rc: $o"
grep -q 'ORPHAN APP USER PURGED: oldapp' "$TMP/log/cipi.log" 2>/dev/null && pass "the removal is logged, with the name" || fail "log: $(cat "$TMP/log/cipi.log" 2>/dev/null)"

if command -v openssl >/dev/null 2>&1; then
    setup '-'
    head -c 32 /dev/urandom | base64 > "$TMP/cfg/.vault_key"
    printf '%s' '{"shop":{},"blog":{}}' | openssl enc -aes-256-cbc -pbkdf2 -salt -pass "file:$TMP/cfg/.vault_key" -out "$TMP/cfg/apps.json" 2>/dev/null
    o=$(sweep)
    [[ "$(removed)" == "oldapp" ]] && pass "apps.json in the vault: decrypted, the same result" || fail "vault: $(removed) / $o"

    echo "--- an apps.json that cannot be read"
    # The key is lost: the next cipi command makes a new one (vault_init), and
    # apps.json no longer decrypts with it.
    rm -f "$TMP/cfg/.vault_key"; : > "$TMP/removed"
    o=$(sweep)
    [[ -z "$(removed)" ]] && pass "the vault cannot be decrypted (a lost key): nothing is removed — every app user was taken for an orphan before" || fail "removed: $(removed)"
    [[ "$o" == *"apps.json could not be read"*"nothing removed"* && "$o" == *"rc=0"* ]] && pass "said, and returns 0" || fail "output: $o"
    grep -q 'ORPHAN SWEEP SKIPPED' "$TMP/log/cipi.log" 2>/dev/null && pass "and logged" || fail "log"
fi
setup 'not json {'
o=$(sweep)
[[ -z "$(removed)" && "$o" == *"could not be read"* ]] && pass "a damaged apps.json: nothing is removed" || fail "damaged: $(removed) / $o"

echo "--- apps.json lists no app"
setup '{}'
o=$(sweep)
[[ -z "$(removed)" && "$o" == *"lists no app"*"nothing removed"* ]] && pass "while cipi-apps has members: nothing is removed, said" || fail "empty: $(removed) / $o"
setup '-'
o=$(sweep)
[[ -z "$(removed)" && "$o" == *"lists no app"* ]] && pass "no apps.json yet (common.sh writes an empty one): the same" || fail "absent: $(removed) / $o"
setup '{}'
sed -i '/cipi-apps/d' "$TMP/users"
o=$(sweep)
[[ -z "$(removed)" && "$o" != *WARN* ]] && pass "no app and no member of cipi-apps: nothing to do, no warning" || fail "nothing: $(removed) / $o"

echo ""; echo "=== ${PASS} passed, ${FAIL} failed ==="; [[ "$FAIL" -eq 0 ]]
