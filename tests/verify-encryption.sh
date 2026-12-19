#!/bin/bash
# Cipi 6.0.0 — encryption at rest: cipi encryption check|enable|unlock|lock|mount|grow|finish|disable.
# One LUKS2 volume; each place that holds data (an app's home, the databases'
# folders, the apps' logs) is copied onto it, checked, and mounted from it
# over its usual path. The plain copies are kept until `finish`.
#
# cryptsetup is a stub — this is not a test of LUKS: "open" makes the volume's
# file appear where the mapper would put the device. Everything else is real
# when the test runs as root where mounts are allowed: the file system, the
# copy (rsync), the bind mounts, owners, modes, ACLs, links. systemctl, nginx
# and apt-get are stubs. encryption.sh and common.sh are real, and every
# command runs under set -euo pipefail, as the cipi binary runs it.
# Run from repo root: bash tests/verify-encryption.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
S="${TMP}/s"
cleanup() {
    local m
    # Whatever the test mounted under its own folder, deepest first.
    while IFS= read -r m; do [[ "$m" == "${TMP}"/* ]] && umount -l "$m" 2>/dev/null; done < <(awk '{ print $5 }' /proc/self/mountinfo 2>/dev/null | sort -r)
    [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] && rm -rf "${TMP:?}"
}
trap cleanup EXIT
echo "=== encryption at rest ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in encryption.sh app.sh completion.sh cipi-api-sudoers.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"

mkdir -p "$S/bin" "$S/cfg" "$S/log" "$S/home" "$S/var/lib/mysql" "$S/var/log/cipi-apps" "$S/units" "$S/mapper" "$S/mnt"
# cryptsetup: not LUKS. open puts the volume's file where the device would be.
printf '%s\n' '#!/bin/bash' "echo \"cryptsetup \$*\" >> '$S/calls.log'" "[[ -f '$S/cryptsetup-fails' ]] && exit 1" 'case "$1" in' \
    '    luksFormat|luksAddKey|resize|benchmark) exit 0 ;;' \
    "    luksUUID) echo 11111111-2222-3333-4444-555555555555 ;;" \
    "    open) src=''; name=''; for a in \"\${@:2}\"; do case \"\$a\" in --key-file) skip=1 ;; --*) ;; *) if [[ -n \"\${skip:-}\" ]]; then skip=''; elif [[ -z \"\$src\" ]]; then src=\"\$a\"; else name=\"\$a\"; fi ;; esac; done; ln -sfn \"\$src\" '$S/mapper/'\"\$name\" ;;" \
    "    close) rm -f '$S/mapper/'\"\$2\" ;;" 'esac' 'exit 0' > "$S/bin/cryptsetup"
# systemctl: three services run, and are installed.
printf '%s\n' '#!/bin/bash' "echo \"systemctl \$*\" >> '$S/calls.log'" 'case "$1" in' \
    "    list-units) [[ -f '$S/stopped' ]] || printf '%s loaded active running x\n' php8.5-fpm.service mariadb.service supervisor.service nginx.service ssh.service ;;" \
    "    list-unit-files) printf '%s enabled enabled\n' php8.5-fpm.service mariadb.service supervisor.service nginx.service ;;" \
    "    stop) touch '$S/stopped' ;;" "    start) rm -f '$S/stopped' ;;" 'esac' 'exit 0' > "$S/bin/systemctl"
printf '%s\n' '#!/bin/bash' "echo \"nginx \$*\" >> '$S/calls.log'" 'exit 0' > "$S/bin/nginx"
printf '%s\n' '#!/bin/bash' "echo \"apt-get \$*\" >> '$S/calls.log'" 'exit 0' > "$S/bin/apt-get"
printf '%s\n' '#!/bin/bash' 'exit 0' > "$S/bin/modprobe"
printf '%s\n' '#!/bin/bash' "echo \"resize2fs \$*\" >> '$S/calls.log'" 'exit 0' > "$S/bin/resize2fs"
# rsync: the real one, unless the test asks for a copy to fail on one path.
REAL_RSYNC=$(command -v rsync 2>/dev/null || true)
printf '%s\n' '#!/bin/bash' "[[ -f '$S/rsync-fails-on' ]] && for a in \"\$@\"; do [[ \"\$a\" == \"\$(cat '$S/rsync-fails-on')/\" ]] && exit 23; done" "exec '${REAL_RSYNC:-/bin/false}' \"\$@\"" > "$S/bin/rsync"
chmod +x "$S/bin/cryptsetup" "$S/bin/systemctl" "$S/bin/nginx" "$S/bin/apt-get" "$S/bin/modprobe" "$S/bin/resize2fs" "$S/bin/rsync"
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' PATH=\"$S/bin:\$PATH\"" \
    "export ENC_STATE='$S/cfg/encryption.json' ENC_KEYFILE='$S/cfg/encryption.key' ENC_MOUNT='$S/mnt' ENC_IMAGE='$S/vol.img' ENC_PLAIN='$S/plain' ENC_CRYPTTAB='$S/crypttab' ENC_FSTAB='$S/fstab'" \
    "export ENC_MIN_BYTES=33554432 ENC_UNIT_DIR='$S/units' ENC_HOME='$S/home' ENC_DB_DIRS='$S/var/lib/mysql $S/var/lib/postgresql' ENC_LOG_DIRS='$S/var/log/cipi-apps' ENC_MAPPER='$S/mapper'" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" \
    "log_action() { echo \"\$*\" >> '$S/actions.log'; }" \
    "source '${LIB}/encryption.sh'" \
    '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
H="source '$S/h.sh';"
enc() { bash -c "$H encryption_command \"\$@\"" _ "$@" 2>&1 < /dev/null; }
encj() { bash -c "$H encryption_command \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }
fn() { bash -c "$H \"\$@\"" _ "$@" 2>&1 < /dev/null; }
touch "$S/crypttab"; printf '%s\n' "UUID=abc / ext4 defaults 0 1" > "$S/fstab"
echo '{"shop":{"php":"8.5","domain":"shop.test"},"blog":{"php":"8.5","domain":"blog.test"}}' > "$S/cfg/apps.json"

# Two apps, a database, the logs: owners, modes, links, a sparse file, an ACL.
mkdir -p "$S/home/shop/current/public" "$S/home/shop/shared/storage" "$S/home/shop/.ssh" "$S/home/blog/web" "$S/var/log/cipi-apps/shop" "$S/var/log/cipi-apps/blog" "$S/home/cipi/.ssh"
echo "<?php echo 'shop';" > "$S/home/shop/current/public/index.php"; echo "APP_KEY=base64:abc" > "$S/home/shop/shared/.env"; chmod 640 "$S/home/shop/shared/.env"
echo "key" > "$S/home/shop/.ssh/id_ed25519"; chmod 600 "$S/home/shop/.ssh/id_ed25519"; chmod 700 "$S/home/shop/.ssh"
ln -s ../shared/.env "$S/home/shop/current/.env"; ln "$S/home/shop/current/public/index.php" "$S/home/shop/current/public/index-hard.php"
truncate -s 5M "$S/home/shop/shared/storage/sparse.bin"; head -c 300000 /dev/urandom > "$S/home/shop/shared/storage/upload.bin"
echo "blog" > "$S/home/blog/web/index.php"; head -c 200000 /dev/urandom > "$S/var/lib/mysql/ibdata1"; echo "log line" > "$S/var/log/cipi-apps/shop/nginx-access.log"
echo "ssh-ed25519 AAAA admin" > "$S/home/cipi/.ssh/authorized_keys"
CAN_REAL=false
if [[ $EUID -eq 0 && -n "$REAL_RSYNC" ]] && command -v mkfs.ext4 >/dev/null 2>&1; then
    chown -R 12345:12345 "$S/home/shop"; chown -R 12346:12346 "$S/home/blog"; chown 0:12345 "$S/var/log/cipi-apps/shop"; chmod 750 "$S/home/shop" "$S/var/log/cipi-apps/shop"; chmod 2775 "$S/home/shop/shared/storage"
    command -v setfacl >/dev/null 2>&1 && setfacl -m u:12399:rx "$S/var/log/cipi-apps/shop" 2>/dev/null
    mkdir -p "$TMP/probe-a" "$TMP/probe-b" && mount --bind "$TMP/probe-a" "$TMP/probe-b" 2>/dev/null && umount "$TMP/probe-b" 2>/dev/null \
        && truncate -s 8M "$TMP/probe.img" && mkfs.ext4 -q "$TMP/probe.img" 2>/dev/null && mount "$TMP/probe.img" "$TMP/probe-a" 2>/dev/null && umount "$TMP/probe-a" && CAN_REAL=true
fi
# What a tree looks like: every entry with its type, mode, owner, size, link count, link target — and the content of every file.
snap() { ( cd "$1" && find . -printf '%p %y %m %U:%G %s %n %l\n' | sort; find . -type f -print0 | sort -z | xargs -0 sha256sum 2>/dev/null; command -v getfacl >/dev/null 2>&1 && getfacl -Rsp . 2>/dev/null | grep -v '^# file: \.$' ) | sha256sum | cut -d' ' -f1; }

echo "--- off"
j=$(encj status --json); jq -e '.enabled == false and .unlocked == false and .paths == 0 and (.cpu_aes | type) == "boolean" and .groups == []' <<< "$j" >/dev/null && pass "status --json when off" || fail "status off: $j"
o=$(enc status); [[ "$o" == *"off — the apps, the databases and the logs are on the plain disk"* && "$o" == *"cipi encryption check"* ]] && pass "status says it is off, and where to start" || fail "status text: $o"
o=$(enc check --size=64M); [[ "$o" == *"what it takes"* && "$o" == *"$S/home/shop"* && "$o" == *"$S/var/lib/mysql"* && "$o" == *"$S/var/log/cipi-apps"* && "$o" == *"Data to move"* && "$o" != *"$S/home/cipi"* ]] \
    && pass "check: every app's home, the databases, the logs, their sizes — never the SSH user's home" || fail "check: $o"
o=$(enc check --only=apps,nope); [[ "$o" == *"--only is a list of: apps, db, logs"* ]] && pass "check --only with an unknown group: refused" || fail "only: $o"
o=$(enc check --size=16M); [[ "$o" == *"too small: a volume is at least"* ]] && pass "a volume below the least size: refused" || fail "small: $o"
head -c 40000000 /dev/zero > "$S/home/blog/web/big.bin"; o=$(enc check --size=33M); rm -f "$S/home/blog/web/big.bin"
[[ "$o" == *"is too small for"* ]] && pass "a volume smaller than the data: refused" || fail "smaller than data: $o"
o=$(enc check --size=lots); [[ "$o" == *"--size is a number and a unit"* ]] && pass "--size that is not a size: refused" || fail "size: $o"
o=$(enc check --device="$S/not-a-disk"); [[ "$o" == *"is not a disk"* ]] && pass "--device that is not a disk: refused" || fail "device: $o"
o=$(enc check --only=db --size=64M); [[ "$o" == *"$S/var/lib/mysql"* && "$o" != *"$S/home/shop"* ]] && pass "check --only=db: the databases alone" || fail "only db: $o"

echo "--- enable: what is refused"
o=$(enc enable); [[ "$o" == *"Where does the volume live"* ]] && pass "enable with no place for the volume: asked" || fail "enable empty: $o"
o=$(enc enable --size=64M --device=/dev/sdz); [[ "$o" == *"one of the two"* ]] && pass "--size and --device: one of the two" || fail "both: $o"
o=$(SUDO_USER=www-data enc enable --size=64M --key=keyfile --yes); [[ "$o" == *"does not go through the panel"* && ! -e "$S/vol.img" ]] && pass "from the panel: refused — a disk's key does not go through it" || fail "panel: $o"
o=$(enc enable --size=64M --key=usb --yes); [[ "$o" == *"--key=keyfile"*"--key=passphrase"* ]] && pass "--key that is neither: refused" || fail "key: $o"
o=$(enc enable --size=64M --yes); [[ "$o" == *"Which key?"* ]] && pass "no --key and nobody to ask: asked for it" || fail "no key: $o"
o=$(enc enable --size=64M --key=passphrase --yes); [[ "$o" == *"A passphrase is typed on a terminal"* ]] && pass "a passphrase with no terminal: refused" || fail "passphrase tty: $o"
o=$(enc enable --size=64M --key=keyfile); [[ "$o" == *"--yes to go ahead"* && ! -e "$S/vol.img" ]] && pass "no --yes and nobody to ask: nothing done" || fail "no yes: $o"
for c in unlock lock finish disable grow passphrase; do o=$(enc "$c" --yes); [[ "$o" == *"Encryption is not on"* || "$o" == *"terminal"* ]] || fail "${c} while off: $o"; done
pass "unlock, lock, finish, disable, grow, passphrase while off: said"

echo "--- what the boot is given"
ST='{"enabled":true,"backing":"file","device":"'"$S"'/vol.img","uuid":"u-1","key":"keyfile","paths":[]}'
fn _enc_boot_write "$ST" >/dev/null
grep -q "^cipi-data $S/vol.img $S/cfg/encryption.key luks,discard,nofail$" "$S/crypttab" && grep -q "^$S/mapper/cipi-data $S/mnt ext4 defaults,noatime,nofail,x-systemd.device-timeout=15s 0 2$" "$S/fstab" \
    && pass "key file: crypttab opens the volume with it at boot, fstab mounts it — and neither stops a boot (nofail)" || fail "boot keyfile: $(cat "$S/crypttab" "$S/fstab")"
grep -q "^RequiresMountsFor=$S/mnt$" "$S/units/cipi-encryption-mounts.service" && grep -q 'ExecStart=/usr/local/bin/cipi encryption mount --boot' "$S/units/cipi-encryption-mounts.service" \
    && grep -q '^Before=nginx.service$' "$S/units/cipi-encryption-skeleton.service" && pass "a unit puts the data in its places after the volume; another makes the logs' folders before nginx" || fail "units"
for u in php8.5-fpm mariadb supervisor; do grep -qx 'Requires=cipi-encryption-mounts.service' "$S/units/${u}.service.d/cipi-encryption.conf" && grep -qx 'After=cipi-encryption-mounts.service' "$S/units/${u}.service.d/cipi-encryption.conf" || fail "drop-in ${u}"; done
[[ ! -e "$S/units/nginx.service.d" ]] && pass "PHP-FPM, the database and supervisor wait for the data and do not start without it; nginx does not wait" || fail "nginx drop-in"
fn _enc_boot_write "$(jq -c '.backing = "device" | .device = "/dev/sdb" | .key = "passphrase"' <<< "$ST")" >/dev/null
grep -q '^cipi-data UUID=u-1 none luks,discard,noauto$' "$S/crypttab" && grep -q 'nofail,noauto 0 2$' "$S/fstab" && ! grep -q '^RequiresMountsFor' "$S/units/cipi-encryption-mounts.service" \
    && [[ "$(grep -c '^cipi-data ' "$S/crypttab")" == 1 ]] && pass "passphrase, a disk of its own: by UUID, never opened at boot (noauto) — written once, not twice" || fail "boot passphrase: $(cat "$S/crypttab")"
fn _enc_boot_remove >/dev/null
[[ ! -s "$S/crypttab" && "$(cat "$S/fstab")" == "UUID=abc / ext4 defaults 0 1" && ! -e "$S/units/cipi-encryption-mounts.service" && ! -e "$S/units/mariadb.service.d/cipi-encryption.conf" ]] \
    && pass "taken out: crypttab and fstab are as they were, the units are gone" || fail "boot remove: $(cat "$S/fstab")"

if [[ "$CAN_REAL" == true ]]; then
    echo "--- enable, for real (a file system, the copy, the mounts — not LUKS)"
    b_shop=$(snap "$S/home/shop"); b_blog=$(snap "$S/home/blog"); b_db=$(snap "$S/var/lib/mysql"); b_log=$(snap "$S/var/log/cipi-apps")
    # A copy that fails half way: everything back.
    echo "$S/var/lib/mysql" > "$S/rsync-fails-on"; : > "$S/calls.log"
    o=$(enc enable --size=64M --key=keyfile --yes); rm -f "$S/rsync-fails-on"
    [[ "$o" == *"Encryption was not turned on — the data is where it was"* ]] && ! mountpoint -q "$S/home/shop" && ! mountpoint -q "$S/mnt" && [[ ! -e "$S/vol.img" && ! -e "$S/cfg/encryption.key" && ! -e "$S/cfg/encryption.json" ]] \
        && [[ "$(snap "$S/home/shop")" == "$b_shop" && "$(snap "$S/home/blog")" == "$b_blog" && "$(snap "$S/var/lib/mysql")" == "$b_db" ]] && [[ -z "$(ls -A "$S/plain" 2>/dev/null)" ]] \
        && pass "a copy that fails at the third place: the two already moved are back as they were, the volume and its key are gone" || fail "rollback: $o / $(ls "$S/plain" 2>&1)"
    grep -q 'systemctl start php8.5-fpm.service' "$S/calls.log" && [[ ! -f "$S/stopped" ]] && pass "and the services are started again" || fail "rollback services"
    : > "$S/calls.log"
    o=$(enc enable --size=64M --key=keyfile --yes)
    [[ "$o" == *"Encryption at rest is on: 4 places on $S/vol.img"* && "$o" == *"cipi encryption finish"* && "$o" == *"cipi encryption passphrase"* ]] && pass "enable --size=64M --key=keyfile --yes: on, and what comes next is said" || fail "enable: $o"
    for p in "$S/home/shop" "$S/home/blog" "$S/var/lib/mysql" "$S/var/log/cipi-apps"; do mountpoint -q "$p" || fail "not a mount: $p"; done
    mountpoint -q "$S/mnt" && ! mountpoint -q "$S/home/cipi" && [[ "$(cat "$S/home/cipi/.ssh/authorized_keys")" == "ssh-ed25519 AAAA admin" ]] && pass "each place is a mount of the volume; the SSH user's home is not touched" || fail "mounts"
    [[ "$(snap "$S/home/shop")" == "$b_shop" && "$(snap "$S/home/blog")" == "$b_blog" && "$(snap "$S/var/lib/mysql")" == "$b_db" && "$(snap "$S/var/log/cipi-apps")" == "$b_log" ]] \
        && pass "what is there is what was there: every file's content, type, mode, owner, size, hard links, symlinks, ACLs" || fail "data differs after enable"
    [[ "$(stat -c '%U:%G %a' "$S/home/shop" 2>/dev/null || true)" == "$(stat -c '%U:%G %a' "$S/plain/$(printf '%s' "${S#/}/home/shop" | tr '/' '_')")" ]] && [[ "$(stat -c %a "$S/home/shop/shared/storage")" == 2775 && "$(stat -c %a "$S/home/shop/.ssh/id_ed25519")" == 600 ]] \
        && pass "the mounted folders have the owners and modes of the originals (750, setgid 2775, a 600 key)" || fail "modes: $(stat -c '%U:%G %a' "$S/home/shop")"
    [[ "$(stat -c %b "$S/home/shop/shared/storage/sparse.bin")" -lt 2000 ]] && pass "a sparse file stays sparse" || fail "sparse: $(stat -c %b "$S/home/shop/shared/storage/sparse.bin")"
    [[ "$(stat -c %a "$S/cfg/encryption.key")" == 400 && "$(stat -c %s "$S/cfg/encryption.key")" == 64 && "$(stat -c %a "$S/vol.img")" == 600 ]] && pass "the key file: 64 random bytes, readable by root alone; the volume's file too" || fail "key file"
    grep -q 'cryptsetup luksFormat --type luks2 --cipher aes-xts-plain64 --key-size 512 --hash sha256 --pbkdf argon2id --batch-mode --key-file' "$S/calls.log" && grep -q 'cryptsetup open --key-file .* --allow-discards --perf-no_read_workqueue --perf-no_write_workqueue --persistent' "$S/calls.log" \
        && pass "cryptsetup is asked for LUKS2, AES-XTS 512, argon2id — opened with TRIM and without the kernel's work queues" || fail "cryptsetup calls: $(grep cryptsetup "$S/calls.log" | head -3)"
    stop_line=$(grep -n 'systemctl stop mariadb.service' "$S/calls.log" | head -1 | cut -d: -f1); start_line=$(grep -n 'systemctl start mariadb.service' "$S/calls.log" | tail -1 | cut -d: -f1)
    [[ -n "$stop_line" && -n "$start_line" && "$stop_line" -lt "$start_line" ]] && ! grep -q 'systemctl stop nginx\|systemctl stop ssh' "$S/calls.log" && grep -q 'nginx -s reopen' "$S/calls.log" \
        && pass "PHP-FPM, the database and supervisor are stopped for the move and started after; nginx and SSH never — nginx opens its logs again" || fail "services: stop=$stop_line start=$start_line"
    j=$(encj status --json); jq -e '.enabled and .unlocked and .backing == "file" and .key == "keyfile" and .cipher == "aes-xts-plain64" and .paths == 4 and .mounted_paths == 4 and .plain_copies == 4 and (.apps | sort) == ["blog","shop"] and .groups == ["apps","db","logs"] and .size_bytes > 0 and .used_bytes > 0' <<< "$j" >/dev/null \
        && pass "status --json: on, unlocked, 4 of 4 places, 4 plain copies kept, the room used" || fail "status on: $j"
    o=$(enc status); [[ "$o" == *"on, unlocked"* && "$o" == *"4 of 4 places"* && "$o" == *"4 unencrypted copies from before"* ]] && pass "status: the same, in words" || fail "status text: $o"
    grep -q "^cipi-data $S/vol.img " "$S/crypttab" && [[ -f "$S/units/cipi-encryption-mounts.service" ]] && grep -q 'ENCRYPTION: on' "$S/actions.log" && pass "the boot knows, and it is logged" || fail "boot/log"
    o=$(enc enable --size=64M --key=keyfile --yes); [[ "$o" == *"already on"* ]] && pass "enable twice: already on" || fail "twice: $o"
    echo "written after" > "$S/home/shop/shared/storage/new.txt"; [[ "$(cat "$S/mnt/home/shop/shared/storage/new.txt")" == "written after" ]] && pass "what an app writes now lands on the volume" || fail "write through"

    echo "--- an app made, an app deleted"
    mkdir -p "$S/home/newapp/.ssh"; echo k > "$S/home/newapp/.ssh/authorized_keys"; chown -R 12347:12347 "$S/home/newapp"; chmod 750 "$S/home/newapp"
    jq '. + {"newapp":{"php":"8.5"}}' "$S/cfg/apps.json" > "$S/cfg/apps.json.new" && mv "$S/cfg/apps.json.new" "$S/cfg/apps.json"
    fn encryption_adopt_app newapp >/dev/null
    mountpoint -q "$S/home/newapp" && [[ "$(cat "$S/home/newapp/.ssh/authorized_keys")" == k && "$(stat -c '%u:%g %a' "$S/home/newapp")" == "12347:12347 750" ]] && jq -e '.paths == 5 and .plain_copies == 4 and (.apps | index("newapp") != null)' <<< "$(encj status --json)" >/dev/null \
        && pass "a new app's home goes onto the volume like the others', with no plain copy left behind" || fail "adopt: $(encj status --json)"
    fn encryption_adopt_app newapp >/dev/null; jq -e '.paths == 5' <<< "$(encj status --json)" >/dev/null && pass "asked twice: once" || fail "adopt twice"
    grep -q 'encryption_adopt_app "\$app_user"' "${LIB}/app.sh" && grep -q 'encryption_release_app "\$app"' "${LIB}/app.sh" && pass "cipi app create and cipi app delete do it (lib/app.sh)" || fail "app.sh hooks"
    fn encryption_release_app newapp >/dev/null
    ! mountpoint -q "$S/home/newapp" && [[ ! -e "$S/mnt/home/newapp" && -d "$S/home/newapp" && -z "$(ls -A "$S/home/newapp")" ]] && jq -e '.paths == 4' <<< "$(encj status --json)" >/dev/null \
        && pass "a deleted app leaves the volume: its mount is gone, its folder on the volume too, its place is an empty folder again" || fail "release"
    rmdir "$S/home/newapp"; jq 'del(.newapp)' "$S/cfg/apps.json" > "$S/cfg/apps.json.new" && mv "$S/cfg/apps.json.new" "$S/cfg/apps.json"

    echo "--- lock, unlock, grow"
    o=$(enc lock); [[ "$o" == *"--yes to go ahead"* ]] && mountpoint -q "$S/mnt" && pass "lock with nobody to ask: --yes" || fail "lock no yes: $o"
    : > "$S/calls.log"; o=$(enc lock --yes)
    [[ "$o" == *"Locked: the data cannot be read"* ]] && ! mountpoint -q "$S/mnt" && ! mountpoint -q "$S/home/shop" && ! mountpoint -q "$S/var/lib/mysql" && [[ ! -e "$S/mapper/cipi-data" ]] && grep -q 'cryptsetup close cipi-data' "$S/calls.log" \
        && pass "lock --yes: every mount gone, the volume closed" || fail "lock: $o"
    [[ -z "$(ls -A "$S/home/shop")" && -z "$(ls -A "$S/var/lib/mysql")" ]] && pass "locked, an app's home and the database's folder are empty" || fail "locked content: $(ls -A "$S/home/shop")"
    [[ -d "$S/var/log/cipi-apps/shop" && -d "$S/var/log/cipi-apps/blog" && ! -e "$S/var/log/cipi-apps/shop/nginx-access.log" && "$(stat -c '%g %a' "$S/var/log/cipi-apps/shop")" == "12345 750" ]] \
        && pass "the logs' folders are there, empty, with their owners: nginx starts with the volume locked" || fail "skeleton: $(ls -la "$S/var/log/cipi-apps" 2>&1 | head -5)"
    j=$(encj status --json); jq -e '.enabled and .unlocked == false and .mounted_paths == 0' <<< "$j" >/dev/null && [[ "$(enc status)" == *"locked — the apps and the databases wait: cipi encryption unlock"* ]] && pass "status: locked, and what unlocks it" || fail "status locked: $j"
    o=$(enc mount; echo "rc=$?"); [[ "$o" == *"not open — cipi encryption unlock"*"rc=1"* ]] && pass "mount while locked: says so, status 1 (the boot's unit fails, and what needs the data does not start)" || fail "mount locked: $o"
    o=$(enc finish --yes); [[ "$o" == *"the kept copies are the only readable ones"* ]] && [[ -n "$(ls -A "$S/plain")" ]] && pass "finish while locked: refused — the plain copies are all there is to read" || fail "finish locked: $o"
    o=$(SUDO_USER=www-data enc unlock); [[ "$o" == *"does not go through the panel"* ]] && pass "unlock from the panel: refused" || fail "unlock panel: $o"
    echo "written while locked" > "$S/var/log/cipi-apps/shop/nginx-access.log"
    : > "$S/calls.log"; o=$(enc unlock)
    [[ "$o" == *"Unlocked: the data is in its places"* ]] && mountpoint -q "$S/home/shop" && mountpoint -q "$S/var/log/cipi-apps" && [[ "$(snap "$S/home/blog")" == "$b_blog" && "$(snap "$S/var/lib/mysql")" == "$b_db" ]] \
        && grep -q 'cryptsetup open --key-file' "$S/calls.log" && grep -q 'systemctl start mariadb.service' "$S/calls.log" && grep -q 'nginx -s reopen' "$S/calls.log" \
        && pass "unlock: opened with the key file, everything in its place and as it was, the services started, nginx's logs opened again" || fail "unlock: $o"
    [[ "$(cat "$S/var/log/cipi-apps/shop/nginx-access.log")" == "log line" ]] && pass "the log under the mount is the volume's again" || fail "log after unlock"
    o=$(enc grow --size=32M); [[ "$o" == *"already"* ]] && pass "grow to a smaller size: refused" || fail "grow small: $o"
    : > "$S/calls.log"; o=$(enc grow --size=96M); [[ "$(stat -c %s "$S/vol.img")" == 100663296 ]] && grep -q 'cryptsetup resize cipi-data' "$S/calls.log" && grep -q "resize2fs $S/mapper/cipi-data" "$S/calls.log" \
        && pass "grow --size=96M: the file, then the volume, then the file system — with everything mounted" || fail "grow: $o"

    echo "--- finish, disable"
    o=$(enc finish); [[ "$o" == *"--yes to go ahead"* && -n "$(ls -A "$S/plain")" ]] && pass "finish with nobody to ask: --yes" || fail "finish no yes: $o"
    umount "$S/var/lib/mysql"; o=$(enc finish --yes); [[ "$o" == *"is not served from the volume: nothing is deleted"* && -n "$(ls -A "$S/plain")" ]] && pass "finish with one place not mounted: nothing is deleted" || fail "finish partial: $o"
    enc mount >/dev/null; mountpoint -q "$S/var/lib/mysql" && pass "mount puts back the place that was missing" || fail "mount fixes"
    o=$(enc finish --yes); [[ "$o" == *"The unencrypted copies are deleted"* && ! -e "$S/plain" ]] && jq -e '.plain_copies == 0' <<< "$(encj status --json)" >/dev/null && [[ "$(snap "$S/home/blog")" == "$b_blog" ]] \
        && pass "finish --yes: the plain copies are gone, the data is the volume's alone" || fail "finish: $o"
    o=$(enc finish --yes); [[ "$o" == *"No unencrypted copy is kept"* ]] && pass "finish twice: nothing to delete" || fail "finish twice: $o"
    o=$(SUDO_USER=www-data enc disable --yes); [[ "$o" == *"from a shell on the server"* ]] && pass "disable from the panel: refused" || fail "disable panel: $o"
    rm -f "$S/home/shop/shared/storage/new.txt"; : > "$S/calls.log"
    o=$(enc disable --yes)
    [[ "$o" == *"Encryption is off: the data is on the plain disk again"* ]] && ! mountpoint -q "$S/home/shop" && ! mountpoint -q "$S/var/log/cipi-apps" && ! mountpoint -q "$S/mnt" && [[ ! -e "$S/mapper/cipi-data" ]] \
        && [[ "$(snap "$S/home/shop")" == "$b_shop" && "$(snap "$S/home/blog")" == "$b_blog" && "$(snap "$S/var/lib/mysql")" == "$b_db" ]] \
        && pass "disable --yes: everything back on the plain disk, as it was at the start — content, owners, modes, links" || fail "disable: $o"
    [[ "$(cat "$S/var/log/cipi-apps/shop/nginx-access.log")" == "log line"$'\n'"written while locked" && "$(stat -c '%g %a' "$S/var/log/cipi-apps/shop")" == "12345 750" ]] \
        && pass "the logs too — and what nginx logged while the volume was locked is added to them, not lost" || fail "logs after disable: $(cat "$S/var/log/cipi-apps/shop/nginx-access.log")"
    [[ ! -s "$S/crypttab" && "$(cat "$S/fstab")" == "UUID=abc / ext4 defaults 0 1" && ! -e "$S/units/cipi-encryption-mounts.service" ]] && jq -e '.enabled == false' <<< "$(encj status --json)" >/dev/null && [[ -f "$S/vol.img" && "$o" == *"The volume still exists, closed"* ]] \
        && pass "the boot forgets it; the closed volume and its key are left for the operator to delete" || fail "after disable"
else
    echo "  (not root, or mounts are not allowed here: the move itself is not run — only what is refused and what the boot is given)"
fi

echo "--- the command, the panel, the help"
grep -q 'encryption) _maybe_cmd_help encryption' "${ROOT}/cipi" && pass "cipi encryption is a command" || fail "dispatcher"
[[ "$(grep -c '/usr/local/bin/cipi encryption' "${LIB}/cipi-api-sudoers.sh")" == 1 ]] && grep -q '/usr/local/bin/cipi encryption status --json, ' "${LIB}/cipi-api-sudoers.sh" && pass "the panel may read its status, and nothing else" || fail "sudoers"
grep -q '_help_cmd "cipi encryption enable --size=<N>G"' "${ROOT}/cipi" && sed -n '/^_HELP_TOPICS=/,/)/p' "${ROOT}/cipi" | grep -qE '(^|[ (])encryption([ )]|$)' && grep -q 'sub="status check enable unlock lock passphrase grow finish disable benchmark --json"' "${LIB}/completion.sh" && pass "help and completion" || fail "help"
o=$(enc nope); [[ "$o" == *"Use: cipi encryption status|check|enable"* ]] && pass "an unknown subcommand: the list" || fail "unknown: $o"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
