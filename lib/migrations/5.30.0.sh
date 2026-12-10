#!/bin/bash
#############################################
# Cipi Migration 5.30.0
#
#  Who changed what, whatever the channel (cipi audit):
#
#  1. From now on every change made through cipi — `sudo cipi …` in an SSH
#     session, the panel and the API, cron, systemd timers — is a record of
#     /var/log/cipi/actions.jsonl (root, 600, hash-chained): the user PAM
#     logged in, the SSH key and address of the session, the origin, the
#     command without its secrets, the app. Nothing to install: lib/ is new.
#     This migration writes its first record.
#  2. rsyslog copies those records (cipi-cli) into /var/log/cipi/audit.log
#     too, next to the panel's and the deploys': the rule
#     /etc/rsyslog.d/30-cipi-audit.conf is rewritten and rsyslog restarted —
#     only if it changed. A rule rsyslog refuses is taken out again.
#  3. The panel API may read the ledger (sudoers: `cipi audit`, read-only):
#     rewritten by self-update as every release does.
#  4. Backups: what earlier runs, verifies and fetches left in the backup temp
#     folder (/var/tmp/cipi-bk-*, cipi-verify-*, cipi-restore-*: plain text,
#     readable by any local user) is made root's alone, and a run's or a
#     verify's untouched for a day is removed; a folder of those names that
#     is not root's is named, never touched. The local backup folder is made
#     root's alone again.
#  5. #618: the vhost of every PHP app is written again. Custom and WordPress
#     answer 404 to dumps, backups, editors' copies, logs, ini/dist/lock
#     files, Composer's files and PHP under vendor/; Laravel's let the browser
#     keep Vite's build (public/build/assets). nginx -t refuses them: every
#     one is put back.
#
# No app restarts, nothing is deployed; no log is deleted or shortened.
#############################################
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 5.30.0 — every change made through cipi, from SSH, the panel or cron, in one ledger..."

# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh"
# shellcheck source=/dev/null
source "${CIPI_LIB}/log-audit.sh"

# ── 2 ────────────────────────────────────────────────────────
rs=$(cipi_audit_rsyslog_write 2>/dev/null) || rs="${rs:-failed}"
case "$rs" in
    changed)
        if systemctl restart rsyslog 2>/dev/null; then
            echo "  rsyslog: changes made through cipi copied to ${CIPI_LOG}/audit.log too (cipi-cli)"
        else
            echo "  WARNING: rsyslog did not restart: systemctl status rsyslog"
        fi ;;
    "")       ;;
    rejected) echo "  WARNING: rsyslog refused /etc/rsyslog.d/30-cipi-audit.conf — taken out again; the ledger and syslog still have every record" ;;
    *)        echo "  rsyslog: not installed here — the ledger and syslog still have every record" ;;
esac

# ── 1 ────────────────────────────────────────────────────────
touch "${CIPI_LOG}/actions.jsonl" 2>/dev/null || true
chown root:root "${CIPI_LOG}/actions.jsonl" 2>/dev/null || true
chmod 600 "${CIPI_LOG}/actions.jsonl" 2>/dev/null || true
CIPI_AUDIT_SCRIPT="cipi self-update (migration 5.30.0)" log_action "AUDIT LEDGER STARTED: every change made through cipi is recorded here"
echo "  ledger: ${CIPI_LOG}/actions.jsonl — read it with: cipi audit"

# ── 4 ────────────────────────────────────────────────────────
# Backups staged and fetched in the open. Until now `cipi backup run` staged
# its archives and dumps in <tmpdir>/cipi-bk-<profile>-<time> (0755, files
# 0644) and `cipi backup fetch` decrypted into <tmpdir>/cipi-restore-…, left
# there: a run that stopped half-way, a verify, a fetch, each left plain-text
# backups any local user could read. Root's: made private now (chmod go-rwx);
# a run's or a verify's untouched for a day is removed. A fetched run is the
# admin's — kept, private, and named. One of those names that is NOT root's
# was made by somebody else, perhaps to catch backups: named, never touched.
bk_tmp=/var/tmp
if [[ -f "${CIPI_CONFIG}/backup.json" ]]; then
    bk_tmp=$(vault_read backup.json 2>/dev/null | jq -r '.tmpdir // "/var/tmp"' 2>/dev/null) || bk_tmp=/var/tmp
    [[ -n "$bk_tmp" && "$bk_tmp" == /* ]] || bk_tmp=/var/tmp
fi
# From now on a run refuses a temp folder that is not root's, or that others
# can write in without the sticky bit (/var/tmp is fine): said now, not at the
# next night's run.
if [[ -f "${CIPI_CONFIG}/backup.json" && -d "$bk_tmp" ]]; then
    t_own=$(stat -Lc '%u' -- "$bk_tmp" 2>/dev/null || echo x)
    t_grp=$(stat -Lc '%g' -- "$bk_tmp" 2>/dev/null || echo x)
    t_mode=$(stat -Lc '%a' -- "$bk_tmp" 2>/dev/null || echo 0)
    t_bad=false
    [[ "$t_own" == 0 ]] || t_bad=true
    if (( 8#$t_mode & 8#002 )) || { (( 8#$t_mode & 8#020 )) && [[ "$t_grp" != 0 ]]; }; then
        (( 8#$t_mode & 8#1000 )) || t_bad=true
    fi
    if [[ "$t_bad" == true ]]; then
        echo "  WARNING: the backup temp folder ${bk_tmp} is not root's, or others can write in it and it is not sticky — backups will refuse it from now on."
        echo "           Give them one of root's: cipi backup configure --tmpdir=/var/tmp (or a folder of root's, 0755)"
    fi
fi
bk_dirs=()
for base in "$bk_tmp" /var/tmp; do
    [[ -d "$base" ]] || continue
    while IFS= read -r -d '' d; do bk_dirs+=("$d"); done \
        < <(find "$base" -mindepth 1 -maxdepth 1 -type d \( -name 'cipi-bk-*' -o -name 'cipi-verify-*' -o -name 'cipi-restore-*' \) -print0 2>/dev/null)
    [[ "$base" == /var/tmp ]] && break
done
bk_removed=0; bk_private=0
declare -A bk_seen=()
for d in "${bk_dirs[@]:-}"; do
    [[ -n "$d" && -z "${bk_seen[$d]:-}" ]] || continue
    bk_seen[$d]=1
    owner=$(stat -c '%u' -- "$d" 2>/dev/null) || continue
    if [[ "$owner" != 0 ]]; then
        echo "  WARNING: ${d} is $(stat -c '%U' -- "$d" 2>/dev/null)'s, not root's: Cipi never makes it so — another user made it, perhaps to catch a backup. Look inside, then remove it"
        continue
    fi
    case "${d##*/}" in
        cipi-restore-*)
            chmod -R go-rwx -- "$d" 2>/dev/null || true
            bk_private=$((bk_private + 1))
            echo "  ${d}: a fetched run, decrypted — made root's alone; remove it when you are done"
            ;;
        *)
            if [[ -n "$(find "$d" -maxdepth 0 -mmin +1440 2>/dev/null)" ]]; then
                rm -rf -- "$d" && bk_removed=$((bk_removed + 1))
            else
                chmod -R go-rwx -- "$d" 2>/dev/null || true
                bk_private=$((bk_private + 1))
            fi
            ;;
    esac
done
local_dir=""
[[ -f "${CIPI_CONFIG}/backup.json" ]] && local_dir=$(vault_read backup.json 2>/dev/null | jq -r '.local_dir // ""' 2>/dev/null || true)
local_dir="${local_dir:-/var/backups/cipi}"
[[ -d "$local_dir" && "$local_dir" == /* && "$local_dir" != / ]] && chmod -R go-rwx -- "$local_dir" 2>/dev/null || true
echo "  backups: staged and fetched in private folders from now on (${bk_removed} left-over removed, ${bk_private} made private)"

# ── 5 ────────────────────────────────────────────────────────
# #618: the vhosts of PHP apps written again — custom and WordPress answer 404
# to dumps, backups, editors' copies, logs, ini/dist/lock files, Composer's
# files and PHP under vendor/; Laravel's (PHP-FPM and Octane) let the browser
# keep Vite's build. nginx -t refuses them: every one is put back.
if [[ -f "${CIPI_CONFIG}/apps.json" ]] && command -v nginx >/dev/null 2>&1; then
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/app.sh"
    apps_json=$(vault_read apps.json 2>/dev/null || echo '{}')
    php_apps=$(jq -r 'to_entries[] | select((.value.runtime // "") != "node") | .key' <<< "$apps_json" 2>/dev/null || true)
    if [[ -n "$php_apps" ]] && ! nginx -t >/dev/null 2>&1; then
        # Broken before anything is written: whatever is written could not be
        # told apart from what was already wrong. Left as it is.
        echo "  WARNING: nginx -t fails before any vhost is written — the vhosts of PHP apps are left as they are (#618). Fix nginx, then: cipi app edit <app> --domain=<its domain>"
        php_apps=""
    fi
    if [[ -n "$php_apps" ]]; then
        vb=$(mktemp -d /tmp/cipi-mig-5300.XXXXXX)
        chmod 700 "$vb"
        vh_done=()
        while IFS= read -r a; do
            [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ ]] || continue
            id "$a" &>/dev/null || continue
            [[ -f "/etc/nginx/sites-available/${a}" ]] || continue
            cp -p "/etc/nginx/sites-available/${a}" "${vb}/${a}.vhost"
            if _create_nginx_vhost "$a" "$(app_get "$a" domain)" "$(app_get "$a" php)" >/dev/null 2>&1; then
                vh_done+=("$a")
            else
                cp -p "${vb}/${a}.vhost" "/etc/nginx/sites-available/${a}"
                echo "  WARNING: ${a}: vhost not written again (cipi app edit ${a} --domain=$(app_get "$a" domain) does it)"
            fi
        done <<< "$php_apps"
        if nginx -t >/dev/null 2>&1; then
            systemctl reload nginx >/dev/null 2>&1 || true
            (( ${#vh_done[@]} )) && echo "  vhosts: ${#vh_done[@]} PHP app(s) written again — no dumps, backups, logs or vendor/ PHP from a custom or WordPress web root; Vite's build kept by the browser (#618)"
        else
            for a in ${vh_done[@]+"${vh_done[@]}"}; do
                [[ -f "${vb}/${a}.vhost" ]] && cp -p "${vb}/${a}.vhost" "/etc/nginx/sites-available/${a}"
            done
            nginx -t >/dev/null 2>&1 && systemctl reload nginx >/dev/null 2>&1 || true
            echo "  WARNING: nginx -t refused the new vhosts — every one was put back (check: nginx -t)"
        fi
        rm -rf "$vb"
    fi
fi

echo "Migration 5.30.0 complete"
