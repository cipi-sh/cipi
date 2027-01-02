#!/bin/bash
# Debian next to Ubuntu (#668): what differs between the two.
#  - lib/distro.sh: which one it is, and whether a package is a build of its
#    own archive (fixes come without a new version) or a vendor's.
#  - the repositories: nginx.org, MariaDB.org, Tailscale under debian/, and no
#    PPA; on Ubuntu, everything where it was.
#  - setup.sh: no Exim with cron, security updates from Debian's own origin.
# The libraries run on copies that write under the temp dir, with curl, apt and
# gpg stubbed: no root, no network. setup.sh's release check is in
# verify-setup-ubuntu.sh.
# Run from repo root: bash tests/verify-debian.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Debian next to Ubuntu (#668) ==="

for f in lib/distro.sh lib/php-apt.sh lib/nginx.sh lib/docker.sh lib/zt-mesh.sh setup.sh; do
    bash -n "${ROOT}/${f}" || fail "${f} parses"
done

os() { printf 'ID=%s\nVERSION_ID="%s"\nVERSION_CODENAME=%s\n' "$1" "$2" "$3" > "${TMP}/os-$1"; }
os debian 13 trixie; os ubuntu 24.04 noble
on() { local id="$1"; shift; CIPI_OS_RELEASE="${TMP}/os-${id}" bash -c "$@"; }

echo "--- which one it is"
D="source '${ROOT}/lib/distro.sh';"
[[ "$(on debian "$D"' cipi_os_id; cipi_os_name')" == $'debian\nDebian' ]] && pass "Debian says debian" || fail "Debian: $(on debian "$D"' cipi_os_id')"
[[ "$(on ubuntu "$D"' cipi_os_id; cipi_os_name')" == $'ubuntu\nUbuntu' ]] && pass "Ubuntu says ubuntu" || fail "Ubuntu: $(on ubuntu "$D"' cipi_os_id')"
[[ "$(CIPI_OS_RELEASE="${TMP}/none" bash -c "$D"' cipi_os_id')" == ubuntu ]] && pass "no os-release: Ubuntu, as before" || fail "no os-release"
[[ "$(on debian 'set -euo pipefail; '"$D"' ID=mine; cipi_os_id; echo "$ID"')" == $'debian\nmine' ]] && pass "under set -eu, and no variable of os-release leaks" || fail "os-release leaks"

echo "--- a build of the distribution's own archive, or a vendor's"
check() {   # <distro> <version> <archive|vendor>
    local got=vendor; on "$1" "$D"' cipi_pkg_from_archive "$0"' "$2" && got=archive
    [[ "$got" == "$3" ]] && pass "$1 $2: $3" || fail "$1 $2: ${got}, expected $3"
}
check debian '1.26.3-3+deb13u8' archive
check debian '8.4.11-1~deb13u1' archive
check debian '1.26.3-3' archive
check debian '1.26.3-3+b1' archive
check debian '1.31.11-1~trixie' vendor
check debian '8.5.14-2+debsuryorg13.1+1' vendor
check ubuntu '1.24.0-2ubuntu7.20' archive
check ubuntu '1.31.11-1~noble' vendor
check ubuntu '8.5.14-1+ubuntu24.04.1+deb.sury.org+1' vendor

echo "--- where the repositories are"
# curl answers 200 for the addresses that exist, and notes what it is asked.
mkdir -p "${TMP}/bin" "${TMP}/root/etc/apt/sources.list.d" "${TMP}/root/etc/apt/preferences.d" "${TMP}/root/usr/share/keyrings"
cat > "${TMP}/bin/curl" <<'STUB'
#!/bin/bash
echo "$*" >> "$LOG"
case "$*" in
    *repo/ubuntu/dists/noble/Release*) printf 200 ;;
    *dists/*/Release*|*dists/*/InRelease*) printf 404 ;;
    *) o=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && o="$2"; shift; done; if [[ -n "$o" ]]; then echo KEY > "$o"; else echo KEY; fi ;;
esac
STUB
printf '#!/bin/bash\nwhile [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && o="$2"; shift; done; if [[ -n "${o:-}" ]]; then cat > "$o"; else cat; fi\n' > "${TMP}/bin/gpg"
for c in apt-get add-apt-repository; do printf '#!/bin/bash\necho "%s $*" >> "$LOG"\n' "$c" > "${TMP}/bin/$c"; done
# lsb_release answers for the os-release of the test.
printf '#!/bin/bash\n. "$CIPI_OS_RELEASE"; echo "$VERSION_CODENAME"\n' > "${TMP}/bin/lsb_release"
chmod +x "${TMP}"/bin/*
mkdir -p "${TMP}/lib"; cp "${ROOT}/lib/distro.sh" "${TMP}/lib/"
for f in php-apt nginx; do sed -e "s#/etc/apt/#${TMP}/root/etc/apt/#g" -e "s#/usr/share/keyrings#${TMP}/root/usr/share/keyrings#g" -e "s#/etc/os-release#\${CIPI_OS_RELEASE}#g" "${ROOT}/lib/${f}.sh" > "${TMP}/lib/${f}.sh"; done
L="${TMP}/root/etc/apt/sources.list.d"
lib() {   # <distro> <commands> → what they print; $LOG is what was called
    rm -f "${L:?}"/*; : > "${TMP}/log"
    LOG="${TMP}/log" PATH="${TMP}/bin:${PATH}" on "$1" "source '${TMP}/lib/php-apt.sh'; $2"
}

out=$(lib ubuntu 'mariadb_setup_apt_repo && echo yes'); grep -q 'mariadb-server/11.4/repo/ubuntu noble main' "${L}/mariadb.list" 2>/dev/null && [[ "$out" == yes ]] \
    && pass "MariaDB.org on Ubuntu: under ubuntu/, as before" || fail "MariaDB.org on Ubuntu: ${out} $(cat "${L}"/* 2>/dev/null)"
out=$(lib debian 'mariadb_setup_apt_repo || echo archive; mariadb_apt_source_label'); [[ "$out" == $'archive\nDebian archive' && ! -e "${L}/mariadb.list" ]] && grep -q 'repo/debian/dists/trixie/Release' "${TMP}/log" \
    && pass "MariaDB.org on Debian 13: asked under debian/, not there, and Debian's own MariaDB is used" || fail "MariaDB on Debian: ${out} $(cat "${TMP}/log")"
out=$(lib debian 'php_ondrej_ppa_available trixie || echo none; php_remove_ondrej_ppa_sources; echo "rc=$?"'); [[ "$out" == $'none\nrc=0' ]] && ! grep -q 'launchpad\|add-apt-repository' "${TMP}/log" \
    && pass "Debian: Launchpad is not asked, no PPA is added or removed" || fail "PPA on Debian: ${out} $(cat "${TMP}/log")"

echo "--- nginx.org"
sed -n '/^nginx_setup_mainline_repo()/,/^}/p' "${TMP}/lib/nginx.sh" > "${TMP}/lib/ngx-fn.sh"
for d in debian:trixie ubuntu:noble; do
    rm -f "${L:?}"/*; : > "${TMP}/log"
    LOG="${TMP}/log" PATH="${TMP}/bin:${PATH}" on "${d%%:*}" "source '${TMP}/lib/distro.sh'; source '${TMP}/lib/ngx-fn.sh'; nginx_setup_mainline_repo" >/dev/null 2>&1
    grep -qh "https://nginx.org/packages/mainline/${d%%:*} ${d##*:} nginx" "${L}"/* 2>/dev/null && grep -q "${d%%:*}-\(archive-\)\?keyring" "${TMP}/log" \
        && pass "${d%%:*}: mainline/${d%%:*} ${d##*:}, with its own keyring package" || fail "nginx.org on ${d}: $(cat "${L}"/* "${TMP}/log" 2>/dev/null)"
done

echo "--- setup.sh"
# install_basics with apt stubbed: what each distribution is asked for.
basics() { bash -c 'CIPI_OS="$1"; GREEN=""; NC=""; step_msg() { :; }; _cipi_sanitize_known_broken_apt_sources() { :; }; _cipi_apt_configure_lock_timeout() { :; }; _cipi_apt_update() { :; }; _cipi_apt_install() { echo "apt $*"; }
    source <(sed -n "/^install_basics()/,/^}/p" "$0"); set -euo pipefail; install_basics' "${ROOT}/setup.sh" "$1"; }
out=$(basics debian); [[ "$(head -1 <<< "$out")" == "apt -y -qq --no-install-recommends cron" ]] && pass "Debian: cron first, without the mail server it recommends" || fail "cron on Debian: ${out}"
[[ "$out" == *" sudo rsyslog "* && "$out" != *software-properties-common* ]] && pass "Debian: sudo and rsyslog, which a small one lacks, and no PPA tool" || fail "packages on Debian: ${out}"
out=$(basics ubuntu); [[ "$(wc -l <<< "$out")" -eq 2 && "$out" == *"apt -y -qq software-properties-common curl "* && "$out" != *rsyslog* ]] && pass "Ubuntu: the packages it always had" || fail "packages on Ubuntu: ${out}"
block=$(sed -n '/50cipi-unattended-upgrades <<.UUEOF.$/,/^UUEOF/p' "${ROOT}/setup.sh")
grep -q 'origin=Debian,codename=${distro_codename}-security,label=Debian-Security' <<< "$block" && pass "Debian: unattended-upgrades knows the security archive by its name" || fail "the origin of Debian's security updates"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
