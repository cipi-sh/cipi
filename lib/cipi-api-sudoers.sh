#!/bin/bash
#############################################
# Cipi — www-data sudoers whitelist for the panel API
#
# sudo-rs (Ubuntu 25.10+) allows '*' only as the final argument token.
# Use "db restore *" (not "db restore * *") for multi-arg commands.
#
# 6.3.0 adds `marketplace`: the catalogue (`list --json`, `show`), and what an
# operator does with an entry of it (`install`, `password`, `update`). The set
# is closed (lib/marketplace.sh): an id, never a URL or a package name. What an
# installation adds to the server is what `app create`, `package install`,
# `php install`, `cache` and `ssl install` already do from the panel.
#
# 6.1.0: the commands that give access to the server itself — an SSH key of
# the cipi user, an app sent to another server, a mesh network joined, a
# backup destination, the backup key (_cipi_access_commands, below) — are
# written only while `cipi api access-commands` is on. Whoever took over the
# panel, or a token of it, had with any of them a way in that outlived the
# panel (cipi-sh/gui#50). Off on a panel installed from 6.1.0 on, left on by
# the update where one was there already. `api access-commands --json` (which
# of the two it is) is the panel's to read, never to change. The lines below
# stay one list: write_cipi_api_sudoers leaves out what is off.
#
# 6.0.5 adds `db read-dump` (a dump of `db backup` on standard output, for the
# panel's download: the command takes a file's name, never a path, and writes
# each read in the ledger). The API gives it only to a token that names the
# `dbs-download` ability: full access is not enough.
#
# 6.0.0: the SSH port is moved from the panel with `ssh port move *` — the
# two-step change and nothing else (move takes one port: never --now, never
# --minutes). sudo-rs, the sudo of Ubuntu 25.10+, matches no wildcard inside
# arguments but a bare final '*': a [0-9] there is a line that never matches.
#
# 6.0.0 adds the PHP settings (`ini list`, `ini keys --json`, `ini set`,
# `ini unset`): the server's and each app's, for the panel's PHP pages. What
# may be written is the catalog of lib/ini.sh and nothing else — open_basedir,
# auto_prepend_file, extension and the like are refused by the command, for
# root too. `ini reset` and `ini disable remove` stay the server's: not here.
#
# 5.34.0 also adds `db uninstall` (a database server replaced, MariaDB ⇄
# MySQL, or removed: `--plan --json` says what it would find; the panel asks
# first and passes --yes, and --force only when the person was shown the apps
# that still read the server and said so again).
#
# 5.34.0 adds `app deploy-key` (the key an app reads its repository with:
# shown, --json; --regenerate makes a new one and, with a token for the forge,
# puts it on the repository and takes the old one off — the panel asks first,
# so the command does not: no terminal, no question).
#
# 5.32.0 adds `aws database`, `aws cache`, `aws queues` (RDS, ElastiCache, SQS
# for an app: on, off, status) and `aws instances` (read-only). Deleting stays
# the server's: `database *`, `cache *` and `queues *` reach `destroy`, which
# the commands refuse from www-data, and `instances destroy` is not here.
# It also adds `crowdsec rescue on|off` (issue #627): the rescue listener
# left off — refused without another way back unless `--console-access`
# says the provider's console is one — or turned on again. `rescue token`
# and `rescue rotate` stay on the box: they print and mail the token.
#
# 5.31.0 adds `serverless` (Lambda for a Laravel app): `status`, `doctor`,
# `logs` and `eject` to read; `setup`, `enable`, `disable`, `deploy`,
# `env sync`, `cutover` and `failback`. `serverless run` (artisan on Lambda)
# and `serverless uninstall` stay the server's: not here, and uninstall
# refuses www-data too. It also adds `ban lift` (one source with --from, a
# jail or crowdsec; `ban unban` stays, the same command) and `ban check`.
#
# 5.30.0 adds `audit` (read-only: the ledger of what was changed through cipi
# — over SSH, by cron, by the panel itself — and the check of its chain; the
# panel's Audit trail shows it next to the API's own records).
#
# 5.30.0 also adds `aws` (SES and S3 for an app): `status` and `policy --json`
# to read, `install` (the role is checked, the metadata guard added), `doctor`,
# and `mail`, `storage`, `keys` — on, off, sync, rotate. Deleting stays the
# server's: `mail *` and `storage *` reach `destroy`, which the command refuses
# from www-data, and `aws uninstall` is not here.
#
# 5.29.0 adds the SBOM of an app (`app sbom`: read-only, the document on
# standard output — the command refuses --output from www-data, so root never
# writes a file where the panel says).
#
# 5.28.1 adds the functions disabled for one app (`ini disable list`, `ini
# disable add`): the panel tightens an app's PHP-FPM pool. `ini disable
# remove` stays the server's — not here, and the command refuses www-data too.
#
# 5.26.0 adds `app status` (read-only: the scheduler's last run, the
# processes, the size of the databases and of the Valkey, the checks on the
# .env — the panel's Health section). `app clone *` was here already; it now
# takes a custom app too. `gui export|import` stay the server's: an archive
# with every token of the panel is not made or read for the panel itself.
#
# 5.25.0 adds a certificate of the operator's own for an app (`ssl custom
# <app>`: what is installed, --json; --remove; and the install itself, which
# from www-data takes the certificate and its key on standard input only —
# --pem-stdin, written into the command's stdin by the API in a synchronous
# call, never a job, never kept. A path — --cert=, --key=, --chain= — is
# refused from www-data: it would be a file of the server read as root for
# whoever asks). `ssl install <app> --replace-custom` is `ssl install *`,
# which was already here. The panels' own certificates (`api ssl`, `gui ssl`)
# stay the server's: not here.
#
# 5.25.0 also adds the lock of `nginx real-ip` (80/443 from Cloudflare only,
# without the tunnel): `lock --yes` and `unlock`, nothing after them — so no
# --force: what the command refuses at the shell (a name outside Cloudflare, a
# certificate that renews over HTTP-01) it refuses for the panel.
#
# 5.24.0 adds the server's own domain (`server domain`: its state, set,
# remove --yes, sync — the name is checked by the command, and `set` asks the
# DNS before it writes anything), the Git webhook of an app for every type
# (`app webhook show|auto|rotate`, next to `recreate`), and the previews of a
# branch (`preview list|create|keep|delete`: `create` makes an app under the
# server's domain alone, with a name Cipi chooses; `delete` and `keep` refuse
# what is not a preview — an app is deleted with `app delete`, as before).
# `preview sweep` is the cron's, not the panel's.
#
# 5.22.0 adds HTTP/2 and HTTP/3 (`nginx http2`, `nginx http3`) to the panel's
# Firewall tab: on, off, and the state of each. Each with its arguments
# spelled out, nothing after them — so no --force: an nginx below its
# security floor is refused for the panel as it is at the shell, and from
# www-data --force would be ignored anyway (lib/nginx.sh).
#
# 5.18.0 also adds `cipi sync` for the panel's transfer wizard: this server's
# sync key (`pubkey --raw`), whether a target accepts it (`check`), trusting
# and no longer trusting the key of another server (`trust --key=`, `untrust
# --key=`), and the transfer itself (`push … --import --auto-passphrase`: the
# passphrase of the archive is made by the command, for that one transfer, and
# never goes through the API). `export`, `import` and `list` are not here: an
# archive is not left on, or read from, a path the panel names.
#
# 5.18.0 adds the mesh network of Zero Trust (`zt tailscale`, `zt netbird`)
# to the panel's Zero Trust tab: join (`enable`, the key passed as a flag and
# run synchronously, like every other secret), leave (`disable --yes`), the
# two locks and their unlocks, Tailscale SSH on and off. The commands
# themselves hold the line when sudo comes from www-data (lib/zt-mesh.sh):
# --force is ignored; `lock ssh` wants a login sshd accepted over the mesh
# and a node key that cannot expire; `lock http` and `disable` are refused
# when they would cut the panel's own way to this server (--via=<the address
# the API was called from>), and `lock http` when it would close the page of
# the person at a panel that runs here (--client=<the browser's address>):
# the last arguments. Nothing of Cloudflare's side is here: `zt status` only,
# as before.
#
# 5.17.0 adds, for the panel's new pages: the nginx page cache of an app
# (`cache` — list, on, off, ttl, size, clear: every argument is checked by
# the command, none is a path), Valkey per app from the server's page
# (`valkey list --json`, isolate, share, restart and `flush-shared --yes`,
# which refuses while an app still uses the shared instance — --force is not
# here), an Octane app's PHP by its number and its restart (`frankenphp php`,
# `frankenphp restart`), and how notifications read (`notification timezone`,
# `notification server-name`). Not here: `frankenphp use|import`, as before.
#
# 5.15.0 adds the visitor's address behind Cloudflare (`nginx real-ip`) to
# the panel's Firewall tab: its state, on (`cloudflare`), the ranges fetched
# again, off (`off --yes`: the panel asks first, with what `off` warns of).
# Each with its arguments spelled out, nothing after them.
#
# 5.14.0 adds the panel's Firewall tab: one read of UFW, fail2ban and
# CrowdSec (`firewall status --json`), opening a port (`firewall allow`,
# never `deny`), removing what allow made, blocking an address, the fail2ban
# threshold, unbanning, and CrowdSec — enable (a job; the panel passes its
# own address with --allow), disable (--force there only skips the
# question), its allowlist. `firewall` and `crowdsec enable` ignore --force
# when sudo comes from www-data: the ports the server is reached on, the
# Zero Trust locks and CrowdSec's RAM and real_ip checks hold for the panel.
# Not here: `crowdsec rescue token|rotate` (on-box break-glass) and `crowdsec refresh`.
#
# 5.12.0 adds `cipi notification`: every channel (SMTP, Resend, SES, Slack,
# Discord, Mattermost, Google Chat, Telegram, ntfy, Pushover, webhook) and
# the triggers, read and changed from the panel. Secrets are passed as flags,
# like `smtp configure` always did; the API runs these synchronously, so they
# never reach the panel's jobs table.
#
# 5.10.0 adds `app jit` (JIT per app) and `frankenphp status|upgrade` (the
# FrankenPHP build of Octane apps). Not here: `frankenphp import` (a path on
# the server, for whoever is at its shell) and `frankenphp use`, whose
# --force skips the PHP-minor check.
#
# 5.9.0 adds what the panel's Node, backup and database pages run: Node
# runtimes (install, default, upgrade, remove), the link between a database
# and an app, and the backup profiles — status and archive listings as JSON,
# a run started in the background (--detach comes first on purpose: a plain
# `backup run` would hold the panel's queue worker for as long as it takes),
# verify, and the profiles themselves. Not here, and so not in the panel:
# `backup configure` and `backup destination add|edit|remove` (an S3 secret
# on a command line, which the panel would also keep in its jobs table),
# `backup fetch`, `backup key` and `backup prune`.
#
# 5.18.0 adds SFTP destinations from the panel — `backup sftp add|edit|key|
# test|remove <name> …` (a host, a port, a user, a folder: no secret; Cipi
# makes the key on the server). `backup sftp` touches SFTP destinations only;
# `backup destination add|edit|remove`, which take S3 secrets, stay out.
#
# 5.19.0 lets the panel set up and manage backups whole: `backup configure`
# (on the server; 5.19.1: no bucket), `backup destination add|edit|remove`
# (S3 buckets and SFTP servers), `backup key show --raw` and `key rotate`, and
# `backup prune`. A secret key never rides a command line: from www-data the
# CLI takes it only on standard input (--secret-stdin), which the API writes
# into the command's stdin, in a synchronous call — never a job, never kept,
# never answered back. The folders of `configure` stay the server's: from
# www-data --local-dir and --tmpdir are refused. Still not here: `backup
# fetch` (an archive at a path of the server).
#
# And how Cipi updates itself: `self-update policy` (the signature check and
# the delay; trusting signers takes the fingerprint the person compared).
# Not `self-update` itself: an update is started at the shell or by cron.
#
# The file exists only while something runs PHP as www-data on behalf of a
# person: the panel API (`cipi api <domain>`) or the GUI (`cipi gui <domain>`).
# Until 5.8.5 setup.sh wrote it on every server; with nothing installed it
# was a dormant path from www-data to root (`cipi ssh add` appends a key to
# the cipi admin user). ensure_cipi_api_sudoers() writes it when a panel is
# installed and removes it otherwise; `cipi api`, `cipi gui`, their `remove`
# and the 5.9.0 migration all go through it.
#############################################

# True when the panel API or the GUI is installed, or half-installed: the
# same evidence _api_is_installed / _gui_is_installed look at, so a server
# mid-way through an install or a removal keeps the file. Self-contained on
# purpose — setup.sh and migrations call this before api.sh / gui.sh load.
_cipi_panel_installed() {
    local cfg="${CIPI_CONFIG:-/etc/cipi}" api_root="${CIPI_API_ROOT:-/opt/cipi/api}" gui_root="${CIPI_GUI_ROOT:-/opt/cipi/gui}" pv
    [[ -f "${cfg}/api.json" || -f "${cfg}/gui.json" ]] && return 0
    [[ -f "${api_root}/artisan" || -f "${gui_root}/artisan" ]] && return 0
    [[ -f /etc/nginx/sites-available/cipi-api || -f /etc/nginx/sites-available/cipi-gui ]] && return 0
    [[ -f /etc/systemd/system/cipi-queue.service ]] && return 0
    [[ -f /etc/cron.d/cipi-api || -f /etc/cron.d/cipi-gui ]] && return 0
    for pv in 7.4 8.0 8.1 8.2 8.3 8.4 8.5 8.6; do
        [[ -f "/etc/php/${pv}/fpm/pool.d/cipi-api.conf" || -f "/etc/php/${pv}/fpm/pool.d/cipi-gui.conf" ]] && return 0
    done
    return 1
}

# `cipi api access-commands`: "on", or "off" — which is also what a file that
# is missing, empty or not understood means. The word after "on" says who chose
# it: "kept" is the update to 6.1.0, on a server that had a panel already
# (migration 6.1.0), and `cipi pending` goes on asking until somebody decides.
# Root's, 644 in root:cipi-api 750: the API reads it, to say so in words.
cipi_panel_access_file() { printf '%s' "${CIPI_CONFIG:-/etc/cipi}/panel-access"; }
cipi_panel_access_on() {
    local f w=""
    f=$(cipi_panel_access_file)
    [[ -f "$f" ]] || return 1
    read -r w _ < "$f" 2>/dev/null || true
    [[ "$w" == on ]]
}
cipi_panel_access_kept() {
    local f w="" k=""
    f=$(cipi_panel_access_file)
    [[ -f "$f" ]] || return 1
    read -r w k _ < "$f" 2>/dev/null || true
    [[ "$w" == on && "$k" == kept ]]
}

# Written next to the file and renamed over it: never a half-written answer.
panel_access_write() {   # on|off [kept]
    local f tmp
    f=$(cipi_panel_access_file)
    if declare -f _cipi_ensure_config_writable >/dev/null 2>&1; then _cipi_ensure_config_writable || return 1; fi
    tmp=$(mktemp "$(dirname "$f")/.panel-access.XXXXXX" 2>/dev/null) || return 1
    printf '%s\n' "$*" > "$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$f" || { rm -f "$tmp"; return 1; }
}

# The commands of the whitelist that give access to the server, as they are
# written in it. `backup sftp *` and `backup configure *` also have uses that
# give nothing away (a test, backups on this server alone), `self-update
# policy *` and `api ip-whitelist *` can make things stricter: they stay in
# the whitelist, and the command refuses the rest (panel_access_guard).
_cipi_access_commands() {
    cat <<'EOF'
ssh add *
sync trust *
sync push *
zt tailscale enable *
zt tailscale ssh enable
zt netbird enable *
backup destination add *
backup destination edit *
backup destination remove *
backup key show --raw
EOF
}

# visudo -c -f <file>: flags apart and without -q, the form both sudo and
# sudo-rs accept. No visudo: nothing to check with.
cipi_sudoers_check() {
    command -v visudo >/dev/null 2>&1 || return 0
    visudo -c -f "$1" >/dev/null 2>&1
}

# Written to a temporary file, checked, then put in place: an invalid
# whitelist never reaches the sudoers directory (where it would break sudo for
# everyone) and the previous one stays. On a refusal visudo's own message
# goes to stderr and the function returns 1.
write_cipi_api_sudoers() {
    local target="/etc/sudoers.d/cipi-api" tmp
    tmp=$(mktemp "${TMPDIR:-/tmp}/cipi-api-sudoers.XXXXXX") || return 1
    cat > "$tmp" <<'SUDOEOF'
www-data ALL=(root) NOPASSWD: /usr/local/bin/cipi app create *, \
                               /usr/local/bin/cipi app edit *, \
                               /usr/local/bin/cipi app delete *, \
                               /usr/local/bin/cipi app convert *, \
                               /usr/local/bin/cipi app clone *, \
                               /usr/local/bin/cipi app status *, \
                               /usr/local/bin/cipi app reverb *, \
                               /usr/local/bin/cipi app limits *, \
                               /usr/local/bin/cipi app jit *, \
                               /usr/local/bin/cipi app sbom *, \
                               /usr/local/bin/cipi audit *, \
                               /usr/local/bin/cipi aws status, \
                               /usr/local/bin/cipi aws status *, \
                               /usr/local/bin/cipi aws policy --json, \
                               /usr/local/bin/cipi aws install, \
                               /usr/local/bin/cipi aws doctor *, \
                               /usr/local/bin/cipi aws mail *, \
                               /usr/local/bin/cipi aws storage *, \
                               /usr/local/bin/cipi aws keys *, \
                               /usr/local/bin/cipi aws database *, \
                               /usr/local/bin/cipi aws cache *, \
                               /usr/local/bin/cipi aws queues *, \
                               /usr/local/bin/cipi aws instances, \
                               /usr/local/bin/cipi aws instances --json, \
                               /usr/local/bin/cipi serverless status, \
                               /usr/local/bin/cipi serverless status *, \
                               /usr/local/bin/cipi serverless setup, \
                               /usr/local/bin/cipi serverless setup *, \
                               /usr/local/bin/cipi serverless doctor *, \
                               /usr/local/bin/cipi serverless enable *, \
                               /usr/local/bin/cipi serverless disable *, \
                               /usr/local/bin/cipi serverless deploy *, \
                               /usr/local/bin/cipi serverless env sync *, \
                               /usr/local/bin/cipi serverless logs *, \
                               /usr/local/bin/cipi serverless cutover *, \
                               /usr/local/bin/cipi serverless failback *, \
                               /usr/local/bin/cipi serverless eject *, \
                               /usr/local/bin/cipi ini disable list *, \
                               /usr/local/bin/cipi ini disable add *, \
                               /usr/local/bin/cipi ini list, \
                               /usr/local/bin/cipi ini list *, \
                               /usr/local/bin/cipi ini keys --json, \
                               /usr/local/bin/cipi ini set *, \
                               /usr/local/bin/cipi ini unset *, \
                               /usr/local/bin/cipi app logs read *, \
                               /usr/local/bin/cipi app env *, \
                               /usr/local/bin/cipi app artisan *, \
                               /usr/local/bin/cipi app run *, \
                               /usr/local/bin/cipi app deploy-config *, \
                               /usr/local/bin/cipi app deploy-key *, \
                               /usr/local/bin/cipi app suspend *, \
                               /usr/local/bin/cipi app unsuspend *, \
                               /usr/local/bin/cipi auth create *, \
                               /usr/local/bin/cipi auth edit *, \
                               /usr/local/bin/cipi auth show *, \
                               /usr/local/bin/cipi auth delete *, \
                               /usr/local/bin/cipi basicauth enable *, \
                               /usr/local/bin/cipi basicauth disable *, \
                               /usr/local/bin/cipi basicauth status *, \
                               /usr/local/bin/cipi basicauth agent *, \
                               /usr/local/bin/cipi deploy *, \
                               /usr/local/bin/cipi worker horizon *, \
                               /usr/local/bin/cipi schedule *, \
                               /usr/local/bin/cipi health *, \
                               /usr/local/bin/cipi smtp status, \
                               /usr/local/bin/cipi smtp status *, \
                               /usr/local/bin/cipi smtp configure *, \
                               /usr/local/bin/cipi smtp enable, \
                               /usr/local/bin/cipi smtp disable, \
                               /usr/local/bin/cipi smtp test, \
                               /usr/local/bin/cipi smtp delete, \
                               /usr/local/bin/cipi smtp delete *, \
                               /usr/local/bin/cipi notification status --json, \
                               /usr/local/bin/cipi notification triggers --json, \
                               /usr/local/bin/cipi notification triggers set *, \
                               /usr/local/bin/cipi notification triggers enable-all, \
                               /usr/local/bin/cipi notification triggers disable-all, \
                               /usr/local/bin/cipi notification triggers reset, \
                               /usr/local/bin/cipi notification add *, \
                               /usr/local/bin/cipi notification update *, \
                               /usr/local/bin/cipi notification remove *, \
                               /usr/local/bin/cipi notification test *, \
                               /usr/local/bin/cipi notification enable *, \
                               /usr/local/bin/cipi notification disable *, \
                               /usr/local/bin/cipi alias add *, \
                               /usr/local/bin/cipi alias remove *, \
                               /usr/local/bin/cipi www add *, \
                               /usr/local/bin/cipi www force-to-root *, \
                               /usr/local/bin/cipi www force-from-root *, \
                               /usr/local/bin/cipi www clear *, \
                               /usr/local/bin/cipi www status *, \
                               /usr/local/bin/cipi redirect set *, \
                               /usr/local/bin/cipi redirect enable *, \
                               /usr/local/bin/cipi redirect disable *, \
                               /usr/local/bin/cipi redirect unset *, \
                               /usr/local/bin/cipi redirect add *, \
                               /usr/local/bin/cipi redirect remove *, \
                               /usr/local/bin/cipi redirect list *, \
                               /usr/local/bin/cipi proxy add *, \
                               /usr/local/bin/cipi proxy remove *, \
                               /usr/local/bin/cipi proxy list *, \
                               /usr/local/bin/cipi nginx show *, \
                               /usr/local/bin/cipi nginx set *, \
                               /usr/local/bin/cipi nginx reset *, \
                               /usr/local/bin/cipi nginx real-ip status --json, \
                               /usr/local/bin/cipi nginx real-ip cloudflare, \
                               /usr/local/bin/cipi nginx real-ip sources --json, \
                               /usr/local/bin/cipi nginx real-ip proxy *, \
                               /usr/local/bin/cipi nginx real-ip tunnel, \
                               /usr/local/bin/cipi nginx real-ip tunnel *, \
                               /usr/local/bin/cipi nginx real-ip fastly, \
                               /usr/local/bin/cipi nginx real-ip bunny, \
                               /usr/local/bin/cipi nginx real-ip cloudfront, \
                               /usr/local/bin/cipi nginx real-ip url *, \
                               /usr/local/bin/cipi nginx real-ip proxy-protocol *, \
                               /usr/local/bin/cipi nginx real-ip refresh, \
                               /usr/local/bin/cipi nginx real-ip off --yes, \
                               /usr/local/bin/cipi nginx real-ip lock --yes, \
                               /usr/local/bin/cipi nginx real-ip unlock, \
                               /usr/local/bin/cipi nginx http2 status --json, \
                               /usr/local/bin/cipi nginx http2 on, \
                               /usr/local/bin/cipi nginx http2 off, \
                               /usr/local/bin/cipi nginx http3 status --json, \
                               /usr/local/bin/cipi nginx http3 on, \
                               /usr/local/bin/cipi nginx http3 off, \
                               /usr/local/bin/cipi nginx wildcards --json, \
                               /usr/local/bin/cipi nginx wildcards sync, \
                               /usr/local/bin/cipi rust status --json, \
                               /usr/local/bin/cipi rust install, \
                               /usr/local/bin/cipi rust update, \
                               /usr/local/bin/cipi rust prune, \
                               /usr/local/bin/cipi rust clean *, \
                               /usr/local/bin/cipi go status --json, \
                               /usr/local/bin/cipi go install, \
                               /usr/local/bin/cipi go update, \
                               /usr/local/bin/cipi go clean *, \
                               /usr/local/bin/cipi node list, \
                               /usr/local/bin/cipi node status *, \
                               /usr/local/bin/cipi node restart *, \
                               /usr/local/bin/cipi node install *, \
                               /usr/local/bin/cipi node default *, \
                               /usr/local/bin/cipi node upgrade, \
                               /usr/local/bin/cipi node upgrade *, \
                               /usr/local/bin/cipi node remove *, \
                               /usr/local/bin/cipi ssl install *, \
                               /usr/local/bin/cipi ssl custom *, \
                               /usr/local/bin/cipi ssl force *, \
                               /usr/local/bin/cipi ssl dns *, \
                               /usr/local/bin/cipi ssl trust *, \
                               /usr/local/bin/cipi ssl acme *, \
                               /usr/local/bin/cipi db pitr, \
                               /usr/local/bin/cipi db pitr --json, \
                               /usr/local/bin/cipi db pitr status, \
                               /usr/local/bin/cipi db pitr status --json, \
                               /usr/local/bin/cipi db pitr on *, \
                               /usr/local/bin/cipi db pitr off, \
                               /usr/local/bin/cipi db pitr off --restart, \
                               /usr/local/bin/cipi db pitr base, \
                               /usr/local/bin/cipi db pitr base *, \
                               /usr/local/bin/cipi db pitr points *, \
                               /usr/local/bin/cipi db pitr recover *, \
                               /usr/local/bin/cipi db slowlog, \
                               /usr/local/bin/cipi db slowlog *, \
                               /usr/local/bin/cipi db list, \
                               /usr/local/bin/cipi db list *, \
                               /usr/local/bin/cipi db engines, \
                               /usr/local/bin/cipi db engines --json, \
                               /usr/local/bin/cipi db install *, \
                               /usr/local/bin/cipi db uninstall *, \
                               /usr/local/bin/cipi db default *, \
                               /usr/local/bin/cipi db create *, \
                               /usr/local/bin/cipi db delete *, \
                               /usr/local/bin/cipi db backup *, \
                               /usr/local/bin/cipi db restore *, \
                               /usr/local/bin/cipi db read-dump *, \
                               /usr/local/bin/cipi db password *, \
                               /usr/local/bin/cipi db link *, \
                               /usr/local/bin/cipi db unlink *, \
                               /usr/local/bin/cipi backup status --json, \
                               /usr/local/bin/cipi backup list --json, \
                               /usr/local/bin/cipi backup list --json *, \
                               /usr/local/bin/cipi backup run --detach, \
                               /usr/local/bin/cipi backup run --detach *, \
                               /usr/local/bin/cipi backup verify *, \
                               /usr/local/bin/cipi backup profile add *, \
                               /usr/local/bin/cipi backup profile edit *, \
                               /usr/local/bin/cipi backup profile remove *, \
                               /usr/local/bin/cipi backup profile enable *, \
                               /usr/local/bin/cipi backup profile disable *, \
                               /usr/local/bin/cipi backup destination test, \
                               /usr/local/bin/cipi backup destination test *, \
                               /usr/local/bin/cipi backup sftp *, \
                               /usr/local/bin/cipi backup configure *, \
                               /usr/local/bin/cipi backup destination add *, \
                               /usr/local/bin/cipi backup destination edit *, \
                               /usr/local/bin/cipi backup destination remove *, \
                               /usr/local/bin/cipi backup key show --raw, \
                               /usr/local/bin/cipi backup key rotate, \
                               /usr/local/bin/cipi backup prune, \
                               /usr/local/bin/cipi backup prune *, \
                               /usr/local/bin/cipi self-update policy --json, \
                               /usr/local/bin/cipi self-update policy *, \
                               /usr/local/bin/cipi search status, \
                               /usr/local/bin/cipi search status *, \
                               /usr/local/bin/cipi search list, \
                               /usr/local/bin/cipi search list *, \
                               /usr/local/bin/cipi search enable *, \
                               /usr/local/bin/cipi search disable *, \
                               /usr/local/bin/cipi package list, \
                               /usr/local/bin/cipi package list *, \
                               /usr/local/bin/cipi package install *, \
                               /usr/local/bin/cipi package remove *, \
                               /usr/local/bin/cipi php list, \
                               /usr/local/bin/cipi php list *, \
                               /usr/local/bin/cipi php install *, \
                               /usr/local/bin/cipi php remove *, \
                               /usr/local/bin/cipi php switch *, \
                               /usr/local/bin/cipi frankenphp status, \
                               /usr/local/bin/cipi frankenphp status *, \
                               /usr/local/bin/cipi frankenphp upgrade *, \
                               /usr/local/bin/cipi frankenphp php *, \
                               /usr/local/bin/cipi frankenphp restart *, \
                               /usr/local/bin/cipi cache, \
                               /usr/local/bin/cipi cache *, \
                               /usr/local/bin/cipi optimizer, \
                               /usr/local/bin/cipi optimizer *, \
                               /usr/local/bin/cipi encryption status --json, \
                               /usr/local/bin/cipi storage, \
                               /usr/local/bin/cipi storage --json, \
                               /usr/local/bin/cipi storage status, \
                               /usr/local/bin/cipi storage status --json, \
                               /usr/local/bin/cipi storage install, \
                               /usr/local/bin/cipi storage bucket *, \
                               /usr/local/bin/cipi storage key *, \
                               /usr/local/bin/cipi storage allow *, \
                               /usr/local/bin/cipi storage deny *, \
                               /usr/local/bin/cipi storage link *, \
                               /usr/local/bin/cipi storage unlink *, \
                               /usr/local/bin/cipi storage lifecycle *, \
                               /usr/local/bin/cipi storage cors *, \
                               /usr/local/bin/cipi storage public *, \
                               /usr/local/bin/cipi storage endpoint *, \
                               /usr/local/bin/cipi mailer, \
                               /usr/local/bin/cipi mailer --json, \
                               /usr/local/bin/cipi mailer status, \
                               /usr/local/bin/cipi mailer status --json, \
                               /usr/local/bin/cipi mailer check, \
                               /usr/local/bin/cipi mailer check *, \
                               /usr/local/bin/cipi mailer install *, \
                               /usr/local/bin/cipi mailer port *, \
                               /usr/local/bin/cipi mailer access *, \
                               /usr/local/bin/cipi mailer domain *, \
                               /usr/local/bin/cipi mailer user *, \
                               /usr/local/bin/cipi mailer relay *, \
                               /usr/local/bin/cipi mailer test *, \
                               /usr/local/bin/cipi mailer queue, \
                               /usr/local/bin/cipi mailer queue *, \
                               /usr/local/bin/cipi mailer log, \
                               /usr/local/bin/cipi mailer log *, \
                               /usr/local/bin/cipi mailer tls, \
                               /usr/local/bin/cipi mailer on, \
                               /usr/local/bin/cipi mailer off, \
                               /usr/local/bin/cipi docker, \
                               /usr/local/bin/cipi docker --json, \
                               /usr/local/bin/cipi docker status, \
                               /usr/local/bin/cipi docker status --json, \
                               /usr/local/bin/cipi docker list, \
                               /usr/local/bin/cipi docker list --json, \
                               /usr/local/bin/cipi docker presets, \
                               /usr/local/bin/cipi docker presets --json, \
                               /usr/local/bin/cipi docker install, \
                               /usr/local/bin/cipi docker add *, \
                               /usr/local/bin/cipi docker stage *, \
                               /usr/local/bin/cipi docker key *, \
                               /usr/local/bin/cipi docker login *, \
                               /usr/local/bin/cipi docker logout *, \
                               /usr/local/bin/cipi docker registries, \
                               /usr/local/bin/cipi docker registries --json, \
                               /usr/local/bin/cipi docker show *, \
                               /usr/local/bin/cipi docker start *, \
                               /usr/local/bin/cipi docker stop *, \
                               /usr/local/bin/cipi docker restart *, \
                               /usr/local/bin/cipi docker logs *, \
                               /usr/local/bin/cipi docker pull *, \
                               /usr/local/bin/cipi docker remove *, \
                               /usr/local/bin/cipi marketplace list --json, \
                               /usr/local/bin/cipi marketplace show *, \
                               /usr/local/bin/cipi marketplace install *, \
                               /usr/local/bin/cipi marketplace password *, \
                               /usr/local/bin/cipi marketplace update *, \
                               /usr/local/bin/cipi wp, \
                               /usr/local/bin/cipi wp *, \
                               /usr/local/bin/cipi logs forward, \
                               /usr/local/bin/cipi logs forward --json, \
                               /usr/local/bin/cipi logs forward status, \
                               /usr/local/bin/cipi logs forward status --json, \
                               /usr/local/bin/cipi logs forward test, \
                               /usr/local/bin/cipi logs forward test --json, \
                               /usr/local/bin/cipi secscan, \
                               /usr/local/bin/cipi secscan *, \
                               /usr/local/bin/cipi analytics, \
                               /usr/local/bin/cipi analytics *, \
                               /usr/local/bin/cipi traffic, \
                               /usr/local/bin/cipi traffic *, \
                               /usr/local/bin/cipi swap status --json, \
                               /usr/local/bin/cipi swap resize *, \
                               /usr/local/bin/cipi swap on, \
                               /usr/local/bin/cipi swap off, \
                               /usr/local/bin/cipi swap swappiness *, \
                               /usr/local/bin/cipi balancer, \
                               /usr/local/bin/cipi balancer *, \
                               /usr/local/bin/cipi shield, \
                               /usr/local/bin/cipi shield *, \
                               /usr/local/bin/cipi waf status, \
                               /usr/local/bin/cipi waf status --json, \
                               /usr/local/bin/cipi waf install, \
                               /usr/local/bin/cipi waf upgrade, \
                               /usr/local/bin/cipi waf restart, \
                               /usr/local/bin/cipi waf failure open, \
                               /usr/local/bin/cipi waf failure closed, \
                               /usr/local/bin/cipi valkey list --json, \
                               /usr/local/bin/cipi valkey isolate *, \
                               /usr/local/bin/cipi valkey share *, \
                               /usr/local/bin/cipi valkey restart *, \
                               /usr/local/bin/cipi valkey flush-shared --yes, \
                               /usr/local/bin/cipi ssh list, \
                               /usr/local/bin/cipi ssh list *, \
                               /usr/local/bin/cipi ssh add *, \
                               /usr/local/bin/cipi ssh remove *, \
                               /usr/local/bin/cipi ssh port --json, \
                               /usr/local/bin/cipi ssh port move *, \
                               /usr/local/bin/cipi ssh port confirm --force, \
                               /usr/local/bin/cipi ssh port revert, \
                               /usr/local/bin/cipi service list, \
                               /usr/local/bin/cipi service list *, \
                               /usr/local/bin/cipi service restart *, \
                               /usr/local/bin/cipi status, \
                               /usr/local/bin/cipi version, \
                               /usr/local/bin/cipi zt status, \
                               /usr/local/bin/cipi zt status *, \
                               /usr/local/bin/cipi zt tailscale enable *, \
                               /usr/local/bin/cipi zt tailscale disable --yes, \
                               /usr/local/bin/cipi zt tailscale disable --yes *, \
                               /usr/local/bin/cipi zt tailscale lock ssh --yes, \
                               /usr/local/bin/cipi zt tailscale lock http --yes, \
                               /usr/local/bin/cipi zt tailscale lock http --yes *, \
                               /usr/local/bin/cipi zt tailscale unlock ssh, \
                               /usr/local/bin/cipi zt tailscale unlock http, \
                               /usr/local/bin/cipi zt tailscale ssh enable, \
                               /usr/local/bin/cipi zt tailscale ssh disable, \
                               /usr/local/bin/cipi zt netbird enable *, \
                               /usr/local/bin/cipi zt netbird disable --yes, \
                               /usr/local/bin/cipi zt netbird disable --yes *, \
                               /usr/local/bin/cipi zt netbird lock ssh --yes, \
                               /usr/local/bin/cipi zt netbird lock http --yes, \
                               /usr/local/bin/cipi zt netbird lock http --yes *, \
                               /usr/local/bin/cipi zt netbird unlock ssh, \
                               /usr/local/bin/cipi zt netbird unlock http, \
                               /usr/local/bin/cipi sync pubkey --raw, \
                               /usr/local/bin/cipi sync check *, \
                               /usr/local/bin/cipi sync trust *, \
                               /usr/local/bin/cipi sync untrust *, \
                               /usr/local/bin/cipi sync push *, \
                               /usr/local/bin/cipi monitor list, \
                               /usr/local/bin/cipi monitor list *, \
                               /usr/local/bin/cipi metrics overview *, \
                               /usr/local/bin/cipi metrics status *, \
                               /usr/local/bin/cipi metrics show *, \
                               /usr/local/bin/cipi metrics uptime *, \
                               /usr/local/bin/cipi metrics events *, \
                               /usr/local/bin/cipi metrics retention *, \
                               /usr/local/bin/cipi metrics probe *, \
                               /usr/local/bin/cipi metrics enable, \
                               /usr/local/bin/cipi metrics disable, \
                               /usr/local/bin/cipi metrics heartbeat *, \
                               /usr/local/bin/cipi disk, \
                               /usr/local/bin/cipi disk *, \
                               /usr/local/bin/cipi yml plan *, \
                               /usr/local/bin/cipi yml apply *, \
                               /usr/local/bin/cipi yml auto *, \
                               /usr/local/bin/cipi app webhook recreate *, \
                               /usr/local/bin/cipi app webhook show *, \
                               /usr/local/bin/cipi app webhook auto *, \
                               /usr/local/bin/cipi app webhook rotate *, \
                               /usr/local/bin/cipi server domain status --json, \
                               /usr/local/bin/cipi server domain set *, \
                               /usr/local/bin/cipi server domain remove --yes, \
                               /usr/local/bin/cipi server domain sync, \
                               /usr/local/bin/cipi preview list --json, \
                               /usr/local/bin/cipi preview list *, \
                               /usr/local/bin/cipi preview create *, \
                               /usr/local/bin/cipi preview keep *, \
                               /usr/local/bin/cipi preview delete *, \
                               /usr/local/bin/cipi app fix-permissions, \
                               /usr/local/bin/cipi app fix-permissions *, \
                               /usr/local/bin/cipi api ip-whitelist, \
                               /usr/local/bin/cipi api ip-whitelist *, \
                               /usr/local/bin/cipi api access-commands --json, \
                               /usr/local/bin/cipi firewall status --json, \
                               /usr/local/bin/cipi firewall allow *, \
                               /usr/local/bin/cipi firewall remove *, \
                               /usr/local/bin/cipi firewall block *, \
                               /usr/local/bin/cipi firewall unblock *, \
                               /usr/local/bin/cipi firewall attempts *, \
                               /usr/local/bin/cipi ban unban *, \
                               /usr/local/bin/cipi ban lift *, \
                               /usr/local/bin/cipi ban check *, \
                               /usr/local/bin/cipi crowdsec enable, \
                               /usr/local/bin/cipi crowdsec enable *, \
                               /usr/local/bin/cipi crowdsec disable --force, \
                               /usr/local/bin/cipi crowdsec rescue on, \
                               /usr/local/bin/cipi crowdsec rescue off, \
                               /usr/local/bin/cipi crowdsec rescue off --console-access, \
                               /usr/local/bin/cipi crowdsec allow *, \
                               /usr/local/bin/cipi crowdsec unallow *, \
                               /usr/local/bin/cipi notification timezone *, \
                               /usr/local/bin/cipi notification server-name *, \
                               /usr/local/bin/cipi-read-app-logs *, \
                               /bin/cat /etc/cipi/apps.json
SUDOEOF
    # One rule per 40 commands: sudo-rs (Ubuntu 26.04: 0.2.13) refuses a list
    # of more than about 127 items ("too many items in list"), and the single
    # rule passed that in 5.11.0. sudo reads several rules exactly as one.
    # The commands that give access are left out while they are off (6.1.0).
    local off=""
    cipi_panel_access_on || off=$(_cipi_access_commands)
    CIPI_SUDOERS_OFF="$off" awk -v per=40 '
        BEGIN { m = split(ENVIRON["CIPI_SUDOERS_OFF"], o, "\n"); for (i = 1; i <= m; i++) if (o[i] != "") skip["/usr/local/bin/cipi " o[i]] = 1 }
        { line = $0; sub(/^www-data ALL=\(root\) NOPASSWD: */, "", line); sub(/^[[:space:]]+/, "", line)
          sub(/,[[:space:]]*\\[[:space:]]*$/, "", line); sub(/[[:space:]]+$/, "", line)
          if (line == "") next
          # The rule a command is in does not depend on what is left out.
          rule = int(k / per); k++
          if (!(line in skip)) { cmd[++n] = line; of[n] = rule } }
        END {
            for (i = 1; i <= n; i++) {
                first = (i == 1 || of[i] != of[i - 1]); last = (i == n || of[i] != of[i + 1])
                printf "%s%s%s\n", (first ? "www-data ALL=(root) NOPASSWD: " : "                               "), cmd[i], (last ? "" : ", \\")
            }
        }' "$tmp" > "${tmp}.rules" && mv -f "${tmp}.rules" "$tmp"
    chmod 440 "$tmp" 2>/dev/null || true
    if ! cipi_sudoers_check "$tmp"; then
        echo "  ${target} not updated — visudo refused the new whitelist:" >&2
        visudo -c -f "$tmp" 2>&1 | head -5 | sed 's/^/    /' >&2
        rm -f "$tmp"
        return 1
    fi
    install -m 0440 "$tmp" "$target" 2>/dev/null || { cat "$tmp" > "$target" && chmod 440 "$target"; } || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    return 0
}

# Write the whitelist when a panel is installed, remove it when none is.
# Idempotent and best-effort: never fails the caller. Prints one line
# only when something changed, so setup, install and migrations can show it.
ensure_cipi_api_sudoers() {
    if _cipi_panel_installed; then
        write_cipi_api_sudoers || return 0
    elif [[ -f /etc/sudoers.d/cipi-api ]]; then
        rm -f /etc/sudoers.d/cipi-api 2>/dev/null || return 0
        echo "  /etc/sudoers.d/cipi-api removed (no panel API or GUI installed)"
    fi
    return 0
}
