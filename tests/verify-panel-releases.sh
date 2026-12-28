#!/bin/bash
# The panel's API and GUI are installed and updated from releases alone (6.0.5).
#  GUI. Every server took the tip of `main`: what was merged there reached the
#   panels the same night. Now the highest tag X.Y.Z of github.com/cipi-sh/gui,
#   under its own number — not cipi/gui:@dev, which needed minimum-stability dev
#   for every package of the panel. No release to be found: the panel stays.
#  API. Packagist's latest release. A copy in /opt/cipi/cipi-api, left by the
#   first versions of setup.sh, was installed as cipi/api:@dev in its place.
# git, curl, composer are stubs that write down what they are asked; gui.sh and
# api.sh are real.
# Run from repo root: bash tests/verify-panel-releases.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== The API and the panel: releases only ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in gui.sh api.sh self-update.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
fn() { sed -n "/^${2}() {/,/^}/p" "${LIB}/${1}"; }

S="$TMP/s"; mkdir -p "$S/bin" "$S/gui" "$S/api" "$S/opt" "$S/tar"
cat > "$S/bin/git" <<'EOT'
#!/bin/bash
echo "git $*" >> "$S/calls"
[[ "$1 $2 $3" == "ls-remote --tags --refs" ]] || exit 1
[[ -f "$S/refs" ]] || exit 128
cat "$S/refs"
EOT
# The tarball of a tag holds a panel that says that tag's version; a branch's says 9.9.9.
cat > "$S/bin/curl" <<'EOT'
#!/bin/bash
echo "curl $*" >> "$S/calls"
for a in "$@"; do case "$a" in https://*) url="$a" ;; esac; done
while [[ $# -gt 0 ]]; do [[ "$1" == "-o" ]] && out="$2"; shift; done
v=9.9.9; [[ "$url" =~ /refs/tags/([0-9.]+)\.tar\.gz$ ]] && v="${BASH_REMATCH[1]}"
rm -rf "${S:?}/tar/gui"; mkdir -p "$S/tar/gui/src/Support"
echo '{"name":"cipi/gui"}' > "$S/tar/gui/composer.json"
echo "    public const VERSION = '$v';" > "$S/tar/gui/src/Support/Theme.php"
tar -czf "$out" -C "$S/tar" gui
EOT
chmod +x "$S/bin/"*
export S PATH="$S/bin:$PATH"
cat > "$S/h.sh" <<EOT
set -euo pipefail
CIPI_CONFIG="$S"; CIPI_LIB="${LIB}"; CIPI_GUI_ROOT="$S/gui"; CIPI_API_ROOT="$S/api"
step() { echo "→ \$*"; }; success() { echo "✓ \$*"; }; warn() { echo "[WARN] \$*"; }; error() { echo "[ERROR] \$*" >&2; }
_cipi_run_timed() { shift; "\$@"; }
_cipi_composer_prepare_github() { :; }
# Composer: writes down what it is asked, and puts in the lock what COMPOSER_LOCKS says.
panel_composer() {
    local dir="\$1"; shift; echo "composer[\${dir##*/}] \$*" >> "$S/calls"
    if [[ "\$1" == require ]]; then
        [[ -z "\${COMPOSER_FAILS:-}" ]] || return 2
        jq -n --arg v "\${COMPOSER_LOCKS:-1.64.0}" '{packages: [{name: "cipi/api", version: \$v}]}' > "\$dir/composer.lock"
    fi
    if [[ "\$1" == require || "\$1" == reinstall ]] && [[ -d "$S/opt/cipi-gui" && "\$dir" == *gui ]]; then
        mkdir -p "\$dir/vendor/cipi"; rm -rf "\$dir/vendor/cipi/gui"; cp -a "$S/opt/cipi-gui" "\$dir/vendor/cipi/gui"
    fi
}
source <(sed "s#/opt/cipi/cipi-gui#$S/opt/cipi-gui#g" "${LIB}/gui.sh")
source "${LIB}/api.sh"
ensure_cipi_gui_permissions() { :; }; _gui_create_fpm_pool() { :; }; reload_php_fpm() { :; }; _gui_refresh_theme() { :; }
chown() { :; }; sudo() { :; }; systemctl() { :; }; _api_stop_queue_for_update() { :; }; _api_sync_token_abilities_file() { :; }
EOT
run() { : > "$S/calls"; bash -c "source '$S/h.sh'; \"\$@\"" _ "$@" 2>&1; }
refs() { local t; : > "$S/refs"; for t in "$@"; do printf '%040d\trefs/tags/%s\n' 1 "$t" >> "$S/refs"; done; }

echo "--- which release of the panel"
refs 2.2.2 4.27.0 4.9.0 5.2.0 5.10.0 5.9.1 6.0.0-rc1 v7.0.0 5.11.0-beta.1 nightly 8.0
[[ "$(run _gui_latest_release)" == "5.10.0" ]] && pass "the highest X.Y.Z, by number: 5.10.0 over 5.9.1 — no -rc1, no -beta, no v7.0.0, no 8.0, no nightly" || fail "latest: $(run _gui_latest_release)"
refs nightly 6.0.0-rc1; run _gui_latest_release >/dev/null && fail "a repository with no release gave one" || pass "no release: none, and it says so by its status"
rm -f "$S/refs"; run _gui_latest_release >/dev/null && fail "GitHub does not answer: a release all the same" || pass "GitHub does not answer: the same"

echo "--- cipi gui update, the nightly update"
refs 5.1.0 5.2.0 5.3.0-rc1
out=$(run _gui_update_package); rc=$?
[[ $rc -eq 0 ]] && grep -q 'https://github.com/cipi-sh/gui/archive/refs/tags/5.2.0.tar.gz' "$S/calls" && ! grep -q 'refs/heads' "$S/calls" && pass "it downloads the tag 5.2.0, and no branch" || fail "download rc=${rc}: ${out} $(cat "$S/calls")"
grep -qF 'composer[gui] require cipi/gui:5.2.0 ' "$S/calls" && ! grep -q '@dev' "$S/calls" && pass "Composer is asked for cipi/gui:5.2.0" || fail "require: $(grep require "$S/calls")"
cfg=$(sed -n 's/^composer\[gui\] config --json repositories.cipi-gui //p' "$S/calls")
jq -e --arg u "$S/opt/cipi-gui" '.type == "path" and .url == $u and .options.symlink == false and .options.versions == {"cipi/gui": "5.2.0"}' <<< "$cfg" >/dev/null && pass "the path repository says which version it holds, and copies it" || fail "repository: ${cfg}"
grep -qF 'composer[gui] config minimum-stability stable' "$S/calls" && ! grep -q 'minimum-stability dev' "$S/calls" && pass "minimum-stability goes back to stable, on a panel that had dev" || fail "stability: $(grep stability "$S/calls")"
grep -q 'cipi/gui package updated (5.2.0)' <<< "$out" && pass "and says the version" || fail "says: ${out}"
refs 5.1.0 5.2.0 5.3.0; out=$(run _gui_update_package); grep -q "VERSION = '5.3.0'" "$S/gui/vendor/cipi/gui/src/Support/Theme.php" && pass "a new release: the panel is on it" || fail "next: ${out}"
rm -f "$S/refs"; out=$(run _gui_update_package); rc=$?
[[ $rc -ne 0 ]] && ! grep -q 'curl\|composer' "$S/calls" && grep -q "VERSION = '5.3.0'" "$S/opt/cipi-gui/src/Support/Theme.php" && grep -q 'package unchanged' <<< "$out" && pass "GitHub does not answer: nothing is downloaded, the panel stays as it is" || fail "offline rc=${rc}: ${out} $(cat "$S/calls")"
refs 5.3.0; mkdir -p "$S/build"; run _gui_require_package "$S/build" >/dev/null; grep -qF 'composer[build] require cipi/gui:5.3.0 ' "$S/calls" && pass "cipi gui <domain> and cipi gui upgrade: the same release in the new app" || fail "install: $(cat "$S/calls")"
printf 'nothing here\n' > "$S/opt/cipi-gui/src/Support/Theme.php"; run _gui_composer_path_repo "$S/gui" "$S/opt/cipi-gui" >/dev/null && fail "a copy that does not say its version was wired in" || pass "a copy that does not say its version is not wired in"

echo "--- cipi api update, the nightly update"
mkdir -p "$S/opt/cipi-api"
out=$(run _api_update_package); rc=$?
[[ $rc -eq 0 ]] && grep -qE '^composer\[api\] require cipi/api --' "$S/calls" && ! grep -q '@dev\|repositories.cipi-api path' "$S/calls" && pass "Packagist's cipi/api, with no path repository and no @dev" || fail "api rc=${rc}: ${out} $(cat "$S/calls")"
grep -qF 'composer[api] config --unset repositories.cipi-api' "$S/calls" && grep -qF 'composer[api] config minimum-stability stable' "$S/calls" && pass "a repository of an older version is taken off, minimum-stability is stable" || fail "api config: $(cat "$S/calls")"
out=$(COMPOSER_LOCKS=dev-main run _api_update_package); rc=$?; [[ $rc -ne 0 && "$out" == *"cipi/api went in as dev-main, which is not a release"* ]] && pass "what went in is not a release: said, and the update fails" || fail "dev lock rc=${rc}: ${out}"
for v in 1.64 1.64.0 v2.0.1; do COMPOSER_LOCKS="$v" run _api_require_release "$S/api" >/dev/null || fail "${v} refused"; done; pass "1.64, 1.64.0, v2.0.1 are releases"
out=$(COMPOSER_FAILS=1 run _api_update_package); rc=$?; [[ $rc -eq 2 && "$out" == *"Composer require cipi/api failed (exit 2)"* ]] && pass "Composer fails: its status" || fail "composer fails rc=${rc}: ${out}"

# The same code under another name: Composer keeps both, one of them never updated.
api_json() { jq -n '{require: ([$ARGS.positional[] | {(.): "*"}] | add)}' --args "$@" > "$S/api/composer.json"; }
for other in cipi-sh/api andreapollastri/cipi-api; do
    api_json laravel/framework "$other" cipi/api; out=$(run _api_update_package); rc=$?
    off=$(grep -nxF "composer[api] remove ${other} --no-update --no-interaction --no-ansi" "$S/calls" | cut -d: -f1); req=$(grep -n '^composer\[api\] require cipi/api ' "$S/calls" | cut -d: -f1)
    [[ $rc -eq 0 && -n "$off" && "$off" -lt "${req:-0}" && "$(grep -c ' remove ' "$S/calls")" == 1 && "$out" == *"${other}"* ]] && pass "${other} in composer.json: taken off before cipi/api goes in, and said" || fail "${other} rc=${rc}: ${out} $(cat "$S/calls")"
done
api_json laravel/framework cipi/api; run _api_update_package >/dev/null; ! grep -q ' remove ' "$S/calls" && pass "cipi/api alone: nothing is taken off" || fail "remove: $(cat "$S/calls")"
rm -f "$S/api/composer.json"; run _api_update_package >/dev/null && ! grep -q ' remove ' "$S/calls" && pass "no composer.json to read: nothing is taken off" || fail "no composer.json: $(cat "$S/calls")"
up=$(fn api.sh api_upgrade)
[[ "$(grep -n '_api_require_release "$build" ||' <<< "$up" | cut -d: -f1)" -lt "$(grep -n 'mv "${CIPI_API_ROOT}" ' <<< "$up" | head -1 | cut -d: -f1)" ]] && grep -q 'the API stays as it is' <<< "$up" && pass "cipi api upgrade: no release to put in, no swap" || fail "upgrade order"

echo "--- nowhere else"
live=$(cat "${LIB}/api.sh" "${LIB}/gui.sh" "${LIB}/self-update.sh" "${ROOT}/setup.sh" | grep -vE '^[[:space:]]*#')
! grep -qE '@dev|dev-main|minimum-stability dev|CIPI_GUI_BRANCH|/opt/cipi/cipi-api([^-]|$)|cipi-sh/(gui|api)/archive/refs/heads' <<< "$live" && pass "no @dev, no branch, no development copy in api.sh, gui.sh, self-update.sh, setup.sh" || fail "left: $(grep -nE '@dev|dev-main|minimum-stability dev|CIPI_GUI_BRANCH|/opt/cipi/cipi-api([^-]|$)' <<< "$live")"

# Up to December 2026 Packagist had cipi-sh/api too, from the same repository. Migrations are the releases of the past.
names=$(cat "${LIB}"/*.sh "${ROOT}/setup.sh" "${ROOT}/cipi" | grep -vE '^[[:space:]]*#' | grep -oE '(require|update|reinstall|show|create-project) "?[a-z][a-z-]*/(cipi-)?api\b' | sed -E 's/^[a-z-]+ "?//' | sort | uniq -c | sed 's/^ *//')
[[ "$names" =~ ^[0-9]+\ cipi/api$ ]] && pass "every Composer command for the API names cipi/api (${names%% *})" || fail "names of the API: ${names}"

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
