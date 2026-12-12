#!/bin/bash
# 5.32.2 — a command the panel runs, and what it must install first.
#
# From the panel, saving an S3 destination and saving the SMTP settings ended
# with
#
#   Stopped unexpectedly at backup.sh:200 in _ensure_awscli() (exit 1): "${tmp}/aws/install" --update -i /usr/local/aws-cli -b /usr/local/bin &> /dev/null
#   Stopped unexpectedly at smtp.sh:26 in _smtp_ensure_msmtp() (exit 100): apt-get install -y -qq msmtp msmtp-mta
#
# The panel runs `sudo cipi …` from php-fpm, and since May 2026 the PHP
# packages (deb.sury.org) ship that unit with ProtectSystem=full: a mount
# namespace of its own where /usr and /etc are read-only, for root too. Two
# things were wrong:
#
#  1. cipi could not write under /usr from there. Started through sudo from a
#     mount namespace that is not init's, it now opens /usr, /boot, /efi and
#     /etc again (_cipi_sandbox_open, lib/vault.sh) — those, for that
#     namespace, and nothing that is read-only for another reason.
#  2. what a command installs before it can go on was not checked: any
#     failure — a mirror down, a full disk — was "Stopped unexpectedly …
#     please report it". msmtp, the AWS CLI (one installer now, awscli_ensure,
#     for the backups and for cipi aws), certbot's Cloudflare plugin, PHP:
#     each says what stopped it, in the words of the tool that stopped.
#
# And one thing the fix of GHSA-5g73-w7j4-xj75 (5.30.0) left: a backup run
# stages its files under umask 077, and an AWS CLI first installed from one
# was root's alone.
#
# The namespaces are real ones (unshare -m, read-only bind mounts: what
# ProtectSystem= makes), on folders of this test: they need root. apt-get,
# curl and AWS's installer are stand-ins — no package is installed and
# nothing is downloaded.
# Run from repo root: bash tests/verify-panel-sandbox.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'cd /; rm -rf "${TMP:?}"' EXIT
echo "=== a command the panel runs, and what it installs first (5.32.2) ==="
for c in jq openssl python3 unzip; do command -v "$c" >/dev/null 2>&1 || { echo "  (${c} not installed)"; exit 1; }; done
for f in vault.sh common.sh backup.sh aws.sh smtp.sh ssl.sh php.sh php-apt.sh db.sh serverless.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"

# ── the sandbox of this test: cipi and lib/ with their system paths in a folder ──
SB="${TMP}/sb"
L="${SB}/opt/cipi/lib"; CFG="${SB}/etc/cipi"
mkdir -p "$L" "$CFG" "${SB}/var/log/cipi" "${SB}/var/lib/cipi" "${SB}/bin" "${SB}/usr/bin" "${SB}/usr/local/bin" "${SB}/usr/share/ro" "${SB}/boot" "${SB}/home"
# /home/ first: the other replacements write $SB, which may be under a /home/.
rewrite() {
    sed -e "s|/home/|${SB}/home/|g" -e "s|/opt/cipi/|${SB}/opt/cipi/|g" -e "s|/etc/cipi|${SB}/etc/cipi|g" \
        -e "s|/var/log/cipi|${SB}/var/log/cipi|g" -e "s|/var/lib/cipi|${SB}/var/lib/cipi|g" \
        -e "s|/usr/bin/php|${SB}/bin/php|g" -e "s|/usr/local/bin/|${SB}/bin/|g" \
        -e "s|\"/usr/local/aws-cli\"|\"${SB}/usr/local/aws-cli\"|" -e "s|\"/usr/local/bin\"|\"${SB}/usr/local/bin\"|" \
        -e "s|dirs=(/usr /boot /efi /etc)|dirs=(${SB}/usr ${SB}/boot ${SB}/efi ${SB}/etc)|" \
        -e "s|mountinfo\" /usr /boot /efi /etc |mountinfo\" ${SB}/usr ${SB}/boot ${SB}/efi ${SB}/etc |" \
        -e "s|_cipi_readonly_why /usr;|_cipi_readonly_why ${SB}/usr;|" \
        -e "s|\*:/usr/local/bin:\*|*:${SB}/usr/local/bin:*|" -e "s|PATH=\"/usr/local/bin:\${PATH}\"|PATH=\"${SB}/usr/local/bin:\${PATH}\"|" "$1"
}
for f in "${LIB}"/*.sh; do rewrite "$f" > "${L}/${f##*/}"; done
rewrite "${ROOT}/cipi" > "${SB}/cipi"
cp "${ROOT}/version.md" "${CFG}/version"
grep -q "^readonly CIPI_LIB=\"${L}\"$" "${SB}/cipi" && grep -q "readonly AWSCLI_DIR=\"${SB}/usr/local/aws-cli\"" "${L}/common.sh" && grep -q "readonly AWSCLI_BIN=\"${SB}/usr/local/bin\"" "${L}/common.sh" \
    && grep -q "dirs=(${SB}/usr ${SB}/boot ${SB}/efi ${SB}/etc)" "${L}/vault.sh" && grep -q "mountinfo\" ${SB}/usr ${SB}/boot ${SB}/efi ${SB}/etc " "${SB}/cipi" \
    || { echo "  (the sandbox could not be made: cipi's paths are not the ones this test rewrites)"; exit 1; }

# apt-get: "installs" a package as a file in $SB/usr/bin, as dpkg writes under
# /usr — and says what dpkg says when it cannot. $SB/apt-mode: ok | no-lists
# (update fails) | no-package (install fails, apt's own error).
cat > "${SB}/bin/apt-get" <<STUB
#!/bin/bash
echo "apt-get \$*" >> "${SB}/calls"
mode=\$(cat "${SB}/apt-mode" 2>/dev/null || echo ok); verb=""; pkgs=()
for a in "\$@"; do
    case "\$a" in -o) ;; DPkg::*|Dpkg::*) ;; -*) ;; update|install) [[ -n "\$verb" ]] && pkgs+=("\$a") || verb="\$a" ;; *) pkgs+=("\$a") ;; esac
done
if [[ "\$verb" == update ]]; then [[ "\$mode" == no-lists ]] && { echo "E: Failed to fetch http://archive.ubuntu.com/ubuntu/dists/noble/InRelease  Temporary failure resolving 'archive.ubuntu.com'" >&2; exit 100; }; exit 0; fi
[[ "\$mode" == no-package ]] && { echo "Reading package lists..."; echo "E: Unable to locate package \${pkgs[0]}" >&2; exit 100; }
echo "Selecting previously unselected package \${pkgs[0]}."
for p in "\${pkgs[@]}"; do
    if ! : 2>/dev/null > "${SB}/usr/bin/\${p}"; then
        echo "dpkg: error processing archive /var/cache/apt/archives/\${p}_1_amd64.deb (--unpack):" >&2
        echo " unable to create '/usr/bin/\${p}.dpkg-new' (while processing './usr/bin/\${p}'): Read-only file system" >&2
        echo "E: Sub-process /usr/bin/dpkg returned an error code (1)" >&2
        exit 100
    fi
    chmod +x "${SB}/usr/bin/\${p}"
done
STUB
# curl: AWS's archive is $SB/awscli.zip. $SB/curl-mode: ok | down.
cat > "${SB}/bin/curl" <<STUB
#!/bin/bash
echo "curl \$*" >> "${SB}/calls"
[[ "\$(cat "${SB}/curl-mode" 2>/dev/null)" == down ]] && { echo "curl: (6) Could not resolve host: awscli.amazonaws.com" >&2; exit 6; }
out=""; while [[ \$# -gt 0 ]]; do [[ "\$1" == -o ]] && { out="\$2"; shift; }; shift; done
[[ -n "\$out" ]] && cp "${SB}/awscli.zip" "\$out"
STUB
chmod +x "${SB}/bin/"*
# AWS's installer, as it is in what matters here (read from the real one):
# the version from dist/aws, `mkdir -p "\$INSTALL_DIR" || exit 1`, "Found same
# AWS CLI version … Skipping install" and exit 0, the links last.
# $SB/installer-mode: ok | no-space.
mkdir -p "${TMP}/zip/aws/dist"
printf '#!/bin/sh\necho "aws-cli/2.99.0 Python/3.14.0 Linux/6.8 exe/x86_64"\n' > "${TMP}/zip/aws/dist/aws"
printf '#!/bin/sh\nexit 0\n' > "${TMP}/zip/aws/dist/aws_completer"
cat > "${TMP}/zip/aws/install" <<STUB
#!/bin/sh
echo "install \$*" >> "${SB}/calls"; umask >> "${SB}/calls"
while [ \$# -gt 0 ]; do case "\$1" in -i) ROOT_DIR="\$2"; shift ;; -b) BIN_DIR="\$2"; shift ;; --update) ;; *) echo "Got an unexpected argument: \$1" >&2; exit 1 ;; esac; shift; done
HERE="\$(cd "\$(dirname "\$0")" && pwd)"
V=\$("\$HERE/dist/aws" --version | cut -d ' ' -f 1 | cut -d '/' -f 2)
D="\$ROOT_DIR/v2/\$V"
if [ -d "\$D" ]; then echo "Found same AWS CLI version: \$D. Skipping install."; exit 0; fi
mkdir -p "\$D" || exit 1
if [ "\$(cat "${SB}/installer-mode" 2>/dev/null)" = no-space ]; then echo "cp: error writing '\$D/dist/aws': No space left on device" >&2; rm -rf "\$D"; exit 1; fi
{ cp -r "\$HERE/dist" "\$D/dist" && mkdir -p "\$D/bin" && ln -s ../dist/aws "\$D/bin/aws" && ln -s ../dist/aws_completer "\$D/bin/aws_completer" && ln -snf "\$D" "\$ROOT_DIR/v2/current"; } || { rm -rf "\$D"; exit 1; }
mkdir -p "\$BIN_DIR"; ln -sf "\$ROOT_DIR/v2/current/bin/aws" "\$BIN_DIR/aws"; ln -sf "\$ROOT_DIR/v2/current/bin/aws_completer" "\$BIN_DIR/aws_completer"
echo "You can now run: \$BIN_DIR/aws --version"
STUB
python3 - "$TMP/zip" "${SB}/awscli.zip" <<'PY'
import os, sys, zipfile
src, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, "w") as z:
    for base, _, files in os.walk(src):
        for f in files:
            p = os.path.join(base, f)
            zi = zipfile.ZipInfo(os.path.relpath(p, src)); zi.external_attr = 0o755 << 16
            z.writestr(zi, open(p, "rb").read())
PY
[[ -s "${SB}/awscli.zip" ]] || { echo "  (the stand-in for AWS's archive could not be made)"; exit 1; }

strip() { sed 's/\x1b\[[0-9;]*m//g'; }
# The machine's programs, without the ones this test is about: where msmtp or
# the AWS CLI is installed for real, there would be nothing to install.
mkdir -p "${SB}/sysbin"
for d in /bin /sbin /usr/bin /usr/sbin /usr/local/bin /usr/local/sbin; do
    [[ -d "$d" && ! -L "$d" ]] || continue
    find "$d" -maxdepth 1 \( -type f -o -type l \) ! -name aws ! -name aws_completer ! -name 'msmtp*' -exec ln -sf -t "${SB}/sysbin" {} + 2>/dev/null
done
rm -f "${SB}/sysbin/apt-get" "${SB}/sysbin/curl" "${SB}/sysbin/cipi"
PATHS="${SB}/bin:${SB}/usr/local/bin:${SB}/usr/bin:${SB}/sysbin"
# A function of lib/, under cipi's `set -euo pipefail`. Standard output in OUT,
# standard error in ERR, the status in RC. $AS: who sudo says started it.
call() {
    RC=0
    OUT=$(cd / && env -i PATH="$PATHS" HOME="${SB}/home" TERM=dumb ${AS:+SUDO_UID=33 SUDO_USER="$AS"} ${INIT:+_CIPI_INIT_PROC="$INIT"} bash -c '
        set -euo pipefail
        RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
        readonly CIPI_LIB="$1" CIPI_CONFIG="$2" CIPI_LOG="$3"
        source "${CIPI_LIB}/common.sh"
        eval "$4"' _ "$L" "$CFG" "${SB}/var/log/cipi" "$1" 2>"${TMP}/err" </dev/null | strip) || RC=$?
    ERR=$(strip < "${TMP}/err")
}
reset() { rm -rf "${SB}/usr/local/aws-cli" "${SB}/usr/local/bin/aws" "${SB}/usr/local/bin/aws_completer" "${SB}/usr/bin/msmtp" "${SB}/usr/bin/msmtp-mta" "${SB}/usr/bin/unzip-x"; : > "${SB}/calls"; echo ok > "${SB}/apt-mode"; echo ok > "${SB}/curl-mode"; echo ok > "${SB}/installer-mode"; }
AS=""; INIT=""; reset

# ── which mounts are the sandbox's ───────────────────────────
echo "--- _cipi_sandbox_ro_mounts: read-only for this namespace alone"
cat > "${TMP}/init.mi" <<'MI'
24 1 8:1 / / rw,relatime shared:1 - ext4 /dev/sda1 rw,errors=remount-ro
30 24 8:1 /srv/assets /home/shop/assets ro,relatime shared:1 - ext4 /dev/sda1 rw
31 24 8:16 / /usr/share/frozen ro,relatime shared:9 - ext4 /dev/sdb1 rw
MI
cat > "${TMP}/mine.mi" <<'MI'
124 100 8:1 / / rw,relatime master:1 - ext4 /dev/sda1 rw,errors=remount-ro
125 124 8:1 /usr /usr ro,relatime master:1 - ext4 /dev/sda1 rw,errors=remount-ro
126 124 8:1 /boot /boot ro,relatime master:1 - ext4 /dev/sda1 rw,errors=remount-ro
127 126 8:2 / /boot/efi ro,relatime master:2 - vfat /dev/sda2 rw,fmask=0077
128 124 8:1 /etc /etc ro,relatime master:1 - ext4 /dev/sda1 rw,errors=remount-ro
129 124 8:1 /srv/assets /home/shop/assets ro,relatime master:1 - ext4 /dev/sda1 rw
130 125 8:16 / /usr/share/frozen ro,relatime master:9 - ext4 /dev/sdb1 rw
131 124 0:5 /sys /proc/sys ro,relatime - proc proc rw
132 124 8:1 /usrlocal /usrlocal ro,relatime master:1 - ext4 /dev/sda1 rw
133 124 8:32 / /etc/secrets ro,relatime - ext4 /dev/sdc1 ro
MI
call '_cipi_sandbox_ro_mounts "'"${TMP}/mine.mi"'" "'"${TMP}/init.mi"'" /usr /boot /efi /etc | tr "\n" " "'
[[ "$OUT" == "/boot /boot/efi /etc /usr " ]] && pass "/usr, /boot (and /boot/efi under it) and /etc: read-only here, on a filesystem that is not, and not for init" || fail "the sandbox's mounts: ${OUT} ${ERR}"
grep -q '/usr/share/frozen' <<< "$OUT" && fail "a folder the admin mounted read-only for everybody would be opened" || pass "not a folder the admin mounted read-only for everybody (/usr/share/frozen: init sees it read-only too)"
grep -q '/etc/secrets' <<< "$OUT" && fail "a read-only filesystem would be opened" || pass "not a filesystem that is read-only itself (a disk after an error, a read-only volume)"
grep -q -e '/home/shop' -e '/proc/sys' -e '/usrlocal' <<< "$OUT" && fail "something outside the four trees: ${OUT}" || pass "nothing outside /usr, /boot, /efi, /etc: not an app's home, not /proc/sys, not a name that only starts like one (/usrlocal)"
sed -i 's|^125 124 8:1 /usr /usr ro,|125 124 8:1 /usr /usr rw,|' "${TMP}/mine.mi"
call '_cipi_sandbox_ro_mounts "'"${TMP}/mine.mi"'" "'"${TMP}/init.mi"'" /usr /boot /efi /etc | tr "\n" " "'
[[ "$OUT" == "/boot /boot/efi /etc " ]] && pass "once /usr is open, it is no longer one of them" || fail "after opening: ${OUT}"
call '_cipi_sandbox_ro_mounts "'"${TMP}/mine.mi"'" "'"${TMP}/none"'" /usr /etc; echo "rc=$?"'
[[ "$OUT" == "rc=0" ]] && pass "init's mounts unreadable: nothing is opened on a guess" || fail "no init table: ${OUT}"

# ── what a command installs first ────────────────────────────
echo "--- cipi_apt_install"
reset; call 'cipi_apt_install msmtp msmtp-mta; echo "rc=$?"'
[[ "$OUT" == "rc=0" && -z "$ERR" && -x "${SB}/usr/bin/msmtp" ]] && grep -q 'apt-get -o DPkg::Lock::Timeout=120 install -y -qq msmtp msmtp-mta' "${SB}/calls" \
    && pass "installed: nothing to say, apt waits for the package lock" || fail "install: ${OUT} ${ERR}"
reset; echo no-lists > "${SB}/apt-mode"; call 'cipi_apt_install msmtp; echo "rc=$?"'
[[ "$OUT" == "rc=0" && -x "${SB}/usr/bin/msmtp" ]] && pass "apt-get update fails (a mirror down): the package is installed from the lists that are there" || fail "update down: ${OUT} ${ERR}"
reset; echo no-package > "${SB}/apt-mode"; call 'cipi_apt_install msmtp msmtp-mta || echo "rc=$?"'
[[ "$OUT" == "rc=1" ]] && grep -q '^\[ERROR\] Could not install msmtp msmtp-mta (apt-get install, exit 100):$' <<< "$ERR" && grep -q '^  E: Unable to locate package msmtp$' <<< "$ERR" && ! grep -q 'Reading package lists' <<< "$ERR" \
    && pass "apt cannot: 1, with apt's error — not its whole transcript, and no \"Stopped unexpectedly\"" || fail "apt error: ${OUT} / ${ERR}"

echo "--- _smtp_ensure_msmtp, _ssl_dns_set, cipi php install: checked"
reset; echo no-package > "${SB}/apt-mode"
call 'source "${CIPI_LIB}/smtp.sh"; _smtp_ensure_msmtp; echo "went on"'
[[ $RC -eq 1 && "$OUT" != *"went on"* ]] && grep -q 'Could not install msmtp msmtp-mta' <<< "$ERR" && ! grep -q 'Stopped unexpectedly' <<< "$ERR" && pass "msmtp that apt cannot install: said, and the caller told (it was: Stopped unexpectedly at smtp.sh:26)" || fail "msmtp: rc=${RC} ${OUT} / ${ERR}"
grep -q '_smtp_ensure_msmtp || { echo "  The SMTP settings were not saved." >&2; exit 1; }' "${LIB}/smtp.sh" && grep -q '    _smtp_ensure_msmtp || exit 1' "${LIB}/smtp.sh" && ! grep -q 'apt-get update -qq && apt-get install' "${LIB}/smtp.sh" \
    && pass "cipi smtp configure stops before it saves; cipi smtp test stops" || fail "smtp.sh callers"
grep -q 'cipi_apt_install python3-certbot-dns-cloudflare || { echo "  The token was not saved." >&2; exit 1; }' "${LIB}/ssl.sh" && pass "certbot's Cloudflare plugin (cipi ssl dns set): the same" || fail "ssl.sh"
grep -q 'if ! apt-get install -y -qq $pkgs; then' "${LIB}/php.sh" && grep -q 'apt-get update -qq || warn' "${LIB}/php.sh" && pass "cipi php install: a mirror down is a warning, packages that do not install an error of its own" || fail "php.sh"
grep -q 'add-apt-repository -y ppa:ondrej/php &>/dev/null || return 1' "${LIB}/php-apt.sh" && grep -q 'install -y -qq ca-certificates curl || true' "${LIB}/php-apt.sh" && grep -q 'DPkg::Lock::Timeout=300 update -qq || true' "${LIB}/db.sh" \
    && pass "the PHP repository's setup and PostgreSQL's package lists: no step left to end cipi unchecked" || fail "php-apt.sh / db.sh"

echo "--- awscli_ensure: one installer, for the backups and for cipi aws"
ARCH=$(uname -m); [[ "$ARCH" == arm64 ]] && ARCH=aarch64; [[ "$ARCH" == amd64 ]] && ARCH=x86_64
reset; call 'awscli_ensure; echo "rc=$?"; command -v aws'
[[ "$OUT" == "rc=0"$'\n'"${SB}/usr/local/bin/aws" ]] && grep -q "^curl -fsSL https://awscli.amazonaws.com/awscli-exe-linux-${ARCH}.zip -o " "${SB}/calls" \
    && grep -q "^install --update -i ${SB}/usr/local/aws-cli -b ${SB}/usr/local/bin$" "${SB}/calls" && pass "installed: the build of this machine (${ARCH}), AWS's installer, aws on PATH" || fail "install: ${OUT} / ${ERR} / $(tr '\n' ';' < "${SB}/calls")"
grep -q 'Installing the AWS CLI v2' <<< "$ERR" && grep -q 'AWS CLI aws-cli/2.99.0' <<< "$ERR" && pass "what it says goes to standard error: --json answers on standard output" || fail "messages: out=${OUT} err=${ERR}"
[[ -z "$(ls -d /var/tmp/cipi-awscli.* 2>/dev/null)" ]] && grep -q -- '-o /var/tmp/cipi-awscli\.' "${SB}/calls" && pass "unpacked in /var/tmp (the disk), and removed" || fail "temp folder: $(ls -d /var/tmp/cipi-awscli.* 2>/dev/null) $(grep curl "${SB}/calls")"
: > "${SB}/calls"; call 'awscli_ensure; echo "rc=$?"'
[[ "$OUT" == "rc=0" && ! -s "${SB}/calls" ]] && pass "aws is there: nothing downloaded" || fail "again: ${OUT} $(cat "${SB}/calls")"
reset; call 'umask 077; awscli_ensure; echo "rc=$?"; umask'
[[ "$OUT" == "rc=0"$'\n'"0077" ]] && [[ "$(sed -n 's/^00*22$/22/p' "${SB}/calls")" == "22" ]] && [[ "$(stat -c '%a' "${SB}/usr/local/aws-cli/v2/2.99.0" "${SB}/usr/local/aws-cli/v2/2.99.0/dist/aws" | tr '\n' ' ')" == "755 755 " ]] \
    && pass "from a backup run (umask 077 since 5.30.0): installed 0755 like any other program, and the run keeps its umask" || fail "umask: ${OUT} / $(stat -c '%a %n' "${SB}/usr/local/aws-cli/v2/2.99.0" 2>&1)"
reset; echo down > "${SB}/curl-mode"; call 'awscli_ensure || echo "rc=$?"'
[[ "$OUT" == "rc=1" ]] && grep -q '^\[ERROR\] The AWS CLI could not be downloaded from awscli.amazonaws.com (curl, exit 6):$' <<< "$ERR" && grep -q '^  curl: (6) Could not resolve host' <<< "$ERR" && [[ -z "$(ls -d /var/tmp/cipi-awscli.* 2>/dev/null)" ]] \
    && pass "the download fails: curl's words, nothing left in /var/tmp" || fail "curl down: ${OUT} / ${ERR}"
reset; echo no-space > "${SB}/installer-mode"; call 'awscli_ensure || echo "rc=$?"'
[[ "$OUT" == "rc=1" ]] && grep -q "^\[ERROR\] The AWS CLI's installer stopped (exit 1):$" <<< "$ERR" && grep -q 'No space left on device' <<< "$ERR" \
    && pass "AWS's installer stops: what it said (it went to /dev/null), not \"Stopped unexpectedly at backup.sh:200\"" || fail "installer: ${OUT} / ${ERR}"
reset; call 'awscli_ensure' ; rm -f "${SB}/usr/local/bin/aws" "${SB}/usr/local/bin/aws_completer"; : > "${SB}/calls"
call 'awscli_ensure; echo "rc=$?"; command -v aws'
[[ "$OUT" == "rc=0"$'\n'"${SB}/usr/local/bin/aws" ]] && grep -q '^install ' "${SB}/calls" && pass "an install an earlier run left without its links (the installer finds its version and leaves): the links are made" || fail "half-done: ${OUT} / ${ERR}"
reset; echo down > "${SB}/curl-mode"
call 'source "${CIPI_LIB}/backup.sh"; _ensure_awscli; echo "went on"'
[[ $RC -eq 1 && "$OUT" != *"went on"* ]] && grep -q 'could not be downloaded' <<< "$ERR" && ! grep -q 'Stopped unexpectedly' <<< "$ERR" && pass "the backups (_ensure_awscli): the command ends there, with the reason" || fail "_ensure_awscli: rc=${RC} ${OUT} / ${ERR}"
call 'source "${CIPI_LIB}/aws.sh"; _aws_cli_ensure || echo "rc=$?"'
[[ "$OUT" == "rc=1" ]] && pass "cipi aws (_aws_cli_ensure): the same installer, 1 to its caller" || fail "_aws_cli_ensure: ${OUT} / ${ERR}"
grep -q '^_ensure_awscli() { awscli_ensure || exit 1; }' "${LIB}/backup.sh" && grep -q '^_aws_cli_ensure() { awscli_ensure; }' "${LIB}/aws.sh" && [[ "$(grep -c 'awscli-exe-linux' "${LIB}"/*.sh | grep -vc ':0$')" == "1" ]] \
    && ! grep -q 'aws/install" --update .*&> */dev/null' "${LIB}"/*.sh && pass "one copy of the installer in lib/, and its output no longer thrown away" || fail "two installers, or /dev/null"

grep -q '_cipi_sandbox_open /proc/sys' "${LIB}/serverless.sh" && grep -q 'IP forwarding could not be turned on now' "${LIB}/serverless.sh" \
    && pass "IP forwarding for a Lambda NAT: /proc/sys opened for that write when the sandbox keeps it read-only, and a warning when it is still off" || fail "serverless.sh"

# ── in a sandbox, for real ───────────────────────────────────
echo "--- from a mount namespace of its own where /usr and /etc are read-only (what ProtectSystem=full makes)"
if [[ $EUID -ne 0 ]] || ! command -v unshare >/dev/null 2>&1 || ! unshare -m true 2>/dev/null || ! unshare -m unshare -m true 2>/dev/null; then
    pass "(not root, or no unshare -m here: the checks in a real mount namespace are not run)"
else
    # "The server" is a namespace of this test's, so that nothing is mounted
    # on the machine that runs it; a process left in it stands for init. The
    # sandbox is a second one inside, with $SB/usr and $SB/etc read-only.
    cat > "${TMP}/server.sh" <<'SERVER'
set -uo pipefail
SB="$1"; TMP="$2"; L="${SB}/opt/cipi/lib"; CFG="${SB}/etc/cipi"; PATHS="$3"
R="${TMP}/results"; : > "$R"
ok() { printf 'P\t%s\n' "$*" >> "$R"; }; ko() { printf 'F\t%s\n' "$(tr '\n' '|' <<< "$*")" >> "$R"; }
strip() { sed 's/\x1b\[[0-9;]*m//g'; }
sleep 600 & HOLDER=$!; trap 'kill "$HOLDER" 2>/dev/null' EXIT
INIT="/proc/${HOLDER}"
# A folder the admin made read-only for everybody, under /usr.
mount --bind "${SB}/usr/share/ro" "${SB}/usr/share/ro" && mount -o remount,ro,bind "${SB}/usr/share/ro" || { ko "could not mount in the test's own namespace"; exit 0; }
# <as: "" or www-data> <code> — a function of lib/, on the server
call() {
    RC=0
    OUT=$(cd / && env -i PATH="$PATHS" HOME="${SB}/home" TERM=dumb ${1:+SUDO_UID=33 SUDO_USER="$1"} _CIPI_INIT_PROC="$INIT" bash -c '
        set -euo pipefail
        RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
        readonly CIPI_LIB="$1" CIPI_CONFIG="$2" CIPI_LOG="$3"
        source "${CIPI_LIB}/common.sh"
        eval "$4"' _ "$L" "$CFG" "${SB}/var/log/cipi" "$2" 2>"${TMP}/err" </dev/null | strip; exit "${PIPESTATUS[0]}") || RC=$?
    ERR=$(strip < "${TMP}/err")
}
# <shell code> — in the sandbox: its output in OUT, standard error in ERR
sandboxed() {
    RC=0
    OUT=$(unshare -m bash -c 'mount --rbind "$1/usr" "$1/usr" && mount -o remount,ro,bind "$1/usr" && mount --rbind "$1/etc" "$1/etc" && mount -o remount,ro,bind "$1/etc" || { echo "no sandbox"; exit 9; }
        cd /; eval "$2"' _ "$SB" "$1" 2>"${TMP}/err" </dev/null | strip; exit "${PIPESTATUS[0]}") || RC=$?
    ERR=$(strip < "${TMP}/err")
}
export -f call strip; export SB TMP L CFG PATHS INIT
# cipi itself, as the panel starts it (through sudo) or not
CIPI_AS_PANEL='env -i PATH="$PATHS" HOME="$SB/home" TERM=dumb SUDO_UID=33 SUDO_USER=www-data _CIPI_INIT_PROC="$INIT" bash "$SB/cipi"'
CIPI_NO_SUDO='env -i PATH="$PATHS" HOME="$SB/home" TERM=dumb _CIPI_INIT_PROC="$INIT" bash "$SB/cipi"'
reset() { rm -rf "${SB}/usr/local/aws-cli" "${SB}/usr/local/bin/aws" "${SB}/usr/local/bin/aws_completer" "${SB}/usr/bin/msmtp" "${SB}/usr/bin/msmtp-mta" "${SB}/var/log/cipi/cipi.log"; : > "${SB}/calls"; echo ok > "${SB}/apt-mode"; echo ok > "${SB}/curl-mode"; echo ok > "${SB}/installer-mode"; }

reset
call "" '_cipi_private_mount_ns && echo yes || echo no'
[[ "$OUT" == "no" ]] && ok "on the server itself (a shell, cron): not in a namespace of its own" || ko "server ns: ${OUT} ${ERR}"
sandboxed 'call "" "_cipi_private_mount_ns && echo yes || echo no"; echo "$OUT"; : 2>/dev/null > "$SB/usr/bin/probe" && echo wrote || echo read-only; : 2>/dev/null > "$SB/etc/probe" && echo wrote || echo read-only'
[[ "$OUT" == "yes"$'\n'"read-only"$'\n'"read-only" ]] && ok "in the sandbox: a namespace of its own, /usr and /etc read-only — for root" || ko "sandbox: ${OUT} ${ERR}"

sandboxed 'call "" "_cipi_sandbox_open; echo \"\$_CIPI_SANDBOX_OPENED\""; echo "$OUT"; : 2>/dev/null > "$SB/usr/bin/probe" && : 2>/dev/null > "$SB/etc/probe" && echo wrote; : 2>/dev/null > "$SB/usr/share/ro/probe" && echo "wrote the admin'"'"'s" || echo "the admin'"'"'s: read-only"'
[[ "$OUT" == "${SB}/etc ${SB}/usr"$'\n'"wrote"$'\n'"the admin's: read-only" ]] && ok "_cipi_sandbox_open: /usr and /etc take files again; the folder the admin mounted read-only for everybody, under /usr, is left as it is" || ko "open: ${OUT} ${ERR}"
rm -f "${SB}/usr/bin/probe" "${SB}/etc/probe"
: 2>/dev/null > "${SB}/usr/share/ro/probe" && ko "the server's own read-only mount was opened" || ok "…and outside the sandbox nothing changed"

# cipi, started by the panel
reset
sandboxed "${CIPI_AS_PANEL}"' version; : 2>/dev/null > "$SB/usr/bin/probe" && : 2>/dev/null > "$SB/etc/probe" && echo wrote || echo read-only'
[[ "$OUT" == "Cipi v"*$'\n'"wrote" ]] && ok "cipi started through sudo from the sandbox (the panel): /usr and /etc are open when it starts" || ko "as the panel: ${OUT} ${ERR}"
grep -q "SANDBOX: ${SB}/etc ${SB}/usr opened for writing in the mount namespace of .* (through sudo, by www-data)" "${SB}/var/log/cipi/cipi.log" 2>/dev/null && [[ "$(grep -c SANDBOX "${SB}/var/log/cipi/cipi.log")" == "1" ]] \
    && ok "…and written in cipi.log: what was opened, and for whom" || ko "log: $(cat "${SB}/var/log/cipi/cipi.log" 2>&1)"
rm -f "${SB}/usr/bin/probe" "${SB}/etc/probe" "${SB}/var/log/cipi/cipi.log"
sandboxed "${CIPI_AS_PANEL}"' version >/dev/null; '"${CIPI_AS_PANEL}"' version >/dev/null; grep -c SANDBOX "$SB/var/log/cipi/cipi.log"'
[[ "$OUT" == "1" ]] && ok "the next command finds them open: nothing to do, nothing more logged" || ko "second run: ${OUT} ${ERR}"
rm -f "${SB}/var/log/cipi/cipi.log"
sandboxed "${CIPI_NO_SUDO}"' version; : 2>/dev/null > "$SB/usr/bin/probe" && echo wrote || echo read-only'
[[ "$OUT" == "Cipi v"*$'\n'"read-only" && ! -s "${SB}/var/log/cipi/cipi.log" ]] && ok "not through sudo (a sandboxed unit of the server's own): its sandbox is left alone" || ko "no sudo: ${OUT} ${ERR}"
"${SHELL:-bash}" -c "cd /; ${CIPI_AS_PANEL} version" >/dev/null 2>&1; [[ ! -s "${SB}/var/log/cipi/cipi.log" ]] && ok "through sudo from a shell on the server: nothing to open, nothing logged" || ko "shell: $(cat "${SB}/var/log/cipi/cipi.log")"

# The two reports
reset
sandboxed "${CIPI_AS_PANEL}"' version >/dev/null; call www-data "source \"\${CIPI_LIB}/smtp.sh\"; _smtp_ensure_msmtp; echo rc=\$?"; echo "$OUT"; echo "$ERR" >&2'
[[ "$OUT" == *"msmtp installed"*"rc=0" && -x "${SB}/usr/bin/msmtp" ]] && ok "the SMTP settings, from the panel: msmtp is installed (it was: Stopped unexpectedly at smtp.sh:26 … (exit 100): apt-get install -y -qq msmtp msmtp-mta)" || ko "msmtp from the panel: ${OUT} / ${ERR}"
reset
sandboxed "${CIPI_AS_PANEL}"' version >/dev/null; call www-data "source \"\${CIPI_LIB}/backup.sh\"; _ensure_awscli; command -v aws"; echo "$OUT"; echo "$ERR" >&2'
[[ "$OUT" == "${SB}/usr/local/bin/aws" ]] && ok "an S3 destination, from the panel: the AWS CLI is installed (it was: Stopped unexpectedly at backup.sh:200 in _ensure_awscli() (exit 1))" || ko "aws from the panel: ${OUT} / ${ERR}"

# A sandbox that cannot be opened: mount is refused (a unit without CAP_SYS_ADMIN).
mkdir -p "${TMP}/nomount"; printf '#!/bin/bash\necho "mount: %s: permission denied." >&2\nexit 32\n' '$2' > "${TMP}/nomount/mount"; chmod +x "${TMP}/nomount/mount"
reset
sandboxed 'PATHS="'"${TMP}/nomount"':$PATHS"; '"${CIPI_AS_PANEL/\$PATHS/${TMP}/nomount:\$PATHS}"' version >/dev/null; : 2>/dev/null > "$SB/usr/bin/probe" && echo wrote || echo read-only
           call www-data "source \"\${CIPI_LIB}/smtp.sh\"; _smtp_ensure_msmtp; echo went-on"; echo "rc=$RC $OUT"; echo "$ERR" >&2'
[[ "$OUT" == "read-only"$'\n'"rc=1 "* && "$OUT" != *went-on* ]] && grep -q 'Could not install msmtp msmtp-mta (apt-get install, exit 100):' <<< "$ERR" && grep -q 'Read-only file system' <<< "$ERR" \
    && grep -q "This command runs in a mount namespace of its own.*${SB}/usr is read-only for it alone" <<< "$ERR" && grep -q 'Run the same command from a shell on the server' <<< "$ERR" && ! grep -q 'Stopped unexpectedly' <<< "$ERR" \
    && ok "a sandbox that cannot be opened: msmtp says what apt said, that /usr is read-only for this command alone, and what to do" || ko "closed sandbox, msmtp: ${OUT} / ${ERR}"
reset
sandboxed 'PATHS="'"${TMP}/nomount"':$PATHS"; call www-data "awscli_ensure || echo rc=\$?"; echo "$OUT"; echo "$ERR" >&2'
[[ "$OUT" == "rc=1" ]] && grep -q "^\[ERROR\] The AWS CLI cannot be installed: ${SB}/usr/local/aws-cli is read-only — nothing changed$" <<< "$ERR" && grep -q 'mount namespace of its own' <<< "$ERR" && ! grep -q '^curl' "${SB}/calls" \
    && ok "…the AWS CLI too, before 80 MB are downloaded" || ko "closed sandbox, aws: ${OUT} / ${ERR} / $(cat "${SB}/calls")"
STOP='eval "$(sed -n "/^_cipi_unexpected_stop() {/,/^}/p" "'"${SB}/cipi"'")"; set -E; trap _cipi_unexpected_stop ERR; boom() { false; }; boom; echo went-on'
sandboxed 'PATHS="'"${TMP}/nomount"':$PATHS"; call www-data '"'${STOP}'"'; echo "$ERR"'
grep -q 'Stopped unexpectedly at .* in boom() (exit 1): false' <<< "$OUT" && grep -q "in a sandbox where it cannot write ${SB}/etc ${SB}/usr" <<< "$OUT" && grep -q 'run the same command from a shell on the server' <<< "$OUT" \
    && ok "…and a stop nothing checks says so before it asks for a report" || ko "stop in the sandbox: ${OUT}"
call "" "${STOP}"
grep -q 'Nothing after it ran. Please report it' <<< "$ERR" && ! grep -q 'sandbox' <<< "$ERR" && ok "on the server itself that stop reads as it did" || ko "stop on the server: ${ERR}"

# Without the opening, the installer's own check: the remount every writer tries.
reset
sandboxed 'call "" "awscli_ensure; command -v aws"; echo "$OUT"'
[[ "$OUT" == "${SB}/usr/local/bin/aws" ]] && ok "the AWS CLI from a sandboxed command that did not come through sudo: its two folders are remounted, as cipi's other writers do" || ko "aws without sudo: ${OUT} / ${ERR}"
SERVER
    unshare -m bash "${TMP}/server.sh" "$SB" "$TMP" "$PATHS" 2>"${TMP}/server.err" || true
    if [[ ! -s "${TMP}/results" ]]; then fail "the checks in a mount namespace did not run: $(tail -3 "${TMP}/server.err")"; fi
    while IFS=$'\t' read -r r m; do [[ "$r" == P ]] && pass "$m" || fail "$m"; done < "${TMP}/results"
fi

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
