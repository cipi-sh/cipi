# Changelog

All notable changes to Cipi are documented in this file.

---

## [Unreleased]

### Added

- **Cipi installs on Debian 13, next to Ubuntu 24.04 and 26.04** (#668). The same command, the same server: nginx from nginx.org, PHP 8.2 to 8.6 from sury.org, Valkey, backups, the firewall, and security updates every night from Debian's own archive.
  - **MariaDB is Debian's, 11.8**, a long-term release: MariaDB.org does not build its 11.4 for Debian 13. Debian has no MySQL, and `cipi db switch mysql` says so and changes nothing; a MySQL on another server works, as on Ubuntu (`cipi app create --db-host=`).
  - A small Debian comes without `sudo`, `rsyslog` and a few tools: the installer adds them. It adds no mail server: Debian's `cron` recommends Exim, which nobody asked for. Run it as root: a Debian with a root password has no `sudo` yet.
  - **The other releases of Debian are refused, with the reason, before anything is changed.** 12 has Valkey in its backports only, at 8.0.1, without the security fixes that came after. 11 is out of support, and sury.org no longer builds PHP for it. 14 is not out, and neither nginx.org nor sury.org builds for it yet.
  - **On update** nothing changes on Ubuntu: the same packages from the same addresses.

### Tests

- New: `tests/verify-debian.sh` (21). `tests/verify-setup-ubuntu.sh` has 6 checks more.

## [6.4.0] — 2027-01-02

### Added

- **`cipi link`: a server, or an app, into Cipi for desktop with one paste.** An address, a user, a port, a tunnel and a 40-character password were copied a field at a time. `cipi link server` and `cipi link app <app>` print a link (`cipi://link/1/…`) and a code: the desktop app asks for the code, shows what is inside and saves it in its vault, each database behind its SSH connection. It works for the servers and the apps you have already.
  - **The server's has** SSH as `cipi`, root's password, the root of MariaDB or MySQL and of PostgreSQL, Valkey, Meilisearch. **An app's has** SSH as its user and the database its `.env` names, on this server or elsewhere.
  - **The link is encrypted** (AES-256-GCM) and the code is not in it: the link alone opens nothing. The code is made by Cipi, 125 random bits, and cannot be chosen. Send it another way than the link: who has both has the passwords, and that lasts until you change them.
  - **What Cipi does not keep is not in it, and it says so**: the SSH password of an app that is there already (the server's keys open it; `--reset-ssh-password` makes a new one) and those of the databases made with `cipi db create`. No private key is ever in it.
  - `--api` adds an API token with full access for the desktop app's Servers, never without being asked; `--expires=YYYY-MM-DD` ends the token.
  - A link is printed at the end of an installation, of `cipi app create` and of `cipi marketplace install`, on a terminal only. `cipi link` is for the shell: the panel cannot run it. Every link it makes is logged and notified, as `cipi credentials` is.
- **An app can purge every page under a path but some** (#675). `cipi-cache-clear`, the command an app's own user runs through sudo, purged a page or everything under a prefix. The main site of a WordPress network in sub-folders is `https://example.com/*`, and that prefix is the other sites too: a menu saved on the main site emptied the cache of `https://example.com/shop/` and of all the rest. Now `--except=` keeps what it names, as many times as needed:

  ```bash
  sudo /usr/local/bin/cipi-cache-clear <app> 'https://example.com/*' '--except=https://example.com/shop/*'
  ```

  - It takes the same forms as a page: a path (`/shop/*`, on every domain of the app), one page (`/shop/`), a URL on one of its domains. It wins over whatever else the line names, and it only ever leaves pages where they are.
  - Each one is checked as a page is. One that is not a page of the app refuses the whole line, and nothing is purged. With exceptions and no page, it is every page but those, never the plain clear.
  - The exceptions count among the 500 pages of a call.
  - On disk and in memory, PHP-FPM and Octane alike. With warming on, what was purged is asked for again, as after any purge.
  - `--status` says `"purge_except": true`, so that a caller can tell. An older Cipi refuses the option as "not a page of" the app, and purges nothing.
- **A purge of many URLs takes about half the time.** The app's domains were read from the vault twice for each URL. They are now read a few times for the whole call: in a test container, 500 URLs over 100,000 cached pages take 6 s where they took 12.
- **WordPress networks whose sites are folders: `cipi wp <app> multisite folders`** (#678). With sites at `example.com/one/` and `example.com/two/` the pages opened and the administration of each did not: nginx looked for `/one/wp-login.php`, which is not a file. The option writes the rules such a network needs, for WordPress at the root, on Bedrock and Radicle, and in a custom app. `multisite off` removes them. Off on every app until you turn it on; sites in sub-domains need none.
  - A rule of `cipi shield` on `/wp-admin/*`, and the refusal of a `.php` among the uploads, hold for every site of the network.
  - The page cache of such an app never keeps `/one/wp-json/`, `/one/wp-admin/` and the other addresses it never keeps at the root.
  - WordPress is made a network in its own configuration, as before. nginx is tested before it reloads; refused, nothing changes.
- **An app may change the rules of its own page cache, when root allows it: `cipi cache <app> app-rules on`** (#684). Who manages a site knows which cookie its currency switcher sets and which parameters its campaigns carry, and had to ask whoever has root. With the option on, the app's own user changes its cookies, its tracking parameters and its paths:

  ```bash
  sudo /usr/local/bin/cipi-cache-rules <app> cookies add wmc_current_currency
  ```

  - Those three lists, of its own app, and nothing else: not the time, the size, on and off. Cipi's own rules stay. The checks and the maximums are those of `cipi cache`, and a parameter that WordPress or WooCommerce reads (`s`, `p`, `add-to-cart`…) is refused.
  - The answer is one line of JSON, with `active`: whether nginx applies the rule now. `cipi-cache-clear <app> --status` and `cipi cache <app> --json` say `app_rules`.
  - Each change reloads nginx, which serves every app: 10 in 10 minutes for an app. One that changes nothing does not count.
  - Off on every app until root turns it on. Who takes over the site could change these lists too; the worst is a wrong parameter, which makes pages of that app be served as one.

### Fixed

- **Root of MariaDB or MySQL could not sign in through an SSH tunnel.** The connection that `cipi credentials` prints, and the one in its CSV, were refused whatever the password (`Host '127.0.0.1' is not allowed to connect`): Cipi made root for the socket only. Root is now let in at `127.0.0.1` too, with the same password, as the users of the apps always were. The server still listens on `127.0.0.1` alone.
  - **On update** it is made on the servers that do not have it. A `root@127.0.0.1` of your own stays as it is.
  - `cipi reset db-password` changes the password of both, and makes it where it is not there.
- **`cipi sync` left behind most of a custom app** (#680, with bkno on its databases). Its files, the databases linked to it and their users stayed on the old server, and the new one had an app with the *Coming soon* page and a database it never had. Now the databases linked to a custom app travel with their users, their passwords and, with `--with-db`, their data; `~/htdocs` travels with `--with-storage`.
  - A database or a user that is on the new server already is not touched.
  - What is not in the archive is said again next to `EXPORT COMPLETE` and `IMPORT COMPLETE`.
  - A custom app keeps its own crontab and gets no Laravel scheduler.
- **An app that came with `cipi sync` could not purge a page of its cache** (#679). The import wrote six of the nine sudo rules `cipi app create` writes: the app's user could empty the cache and not purge a page of it, nor read how it is set up, and a deploy from its webhook ended with no notification and no health check. The import writes all nine. On update, a migration adds the missing ones to the apps imported before.
- **`cipi auth create` said auth.json was linked into the releases, and on WordPress and Symfony it was not** (#681). Composer asked for a password at the next deploy. It is linked now, and `cipi sync` brings it. On a custom app, which has no releases of Cipi's, the command says where Composer reads it from.
  - On update, a migration links the auth.json of the apps that have one with credentials in it, unless their repository has an auth.json of its own.
- **`cipi yml` did not find the cipi.yml of a custom app released by its own Deployer** (#682). It looked in `htdocs`, and the live release is `htdocs/current`. It looks there too, and the commands of `post_deploy` run there.
- **`cipi app env` did not say that the cached pages keep the old values** (#683). After the editor closes it now gives the command that empties the page cache, where it is on, and on Radicle the one that makes Acorn read its configuration again. It empties nothing by itself.
- **`cipi cache <app> object on` named a plugin Composer does not find, on a recent Bedrock or Radicle.** It said `composer require wpackagist-plugin/redis-cache`. Since March 2026 the two take their plugins from WP Packages, where Redis Object Cache is `wp-plugin/redis-cache`, and Composer answered *Could not find a matching version*. Cipi now reads the project's `composer.json` and prints the name its repository has; a project on WPackagist sees the same command as before. Only the text changes: an object cache that is on stays as it is.
- **On Bedrock and Radicle, `cipi cache <app> object` pointed to a button that cannot be pressed.** The last step was *Settings → Redis → Enable Object Cache*, but the two set `DISALLOW_FILE_MODS` outside development, and Redis Object Cache then shows that button disabled. `object on` and the status now give the command that works, `sudo cipi app run <app> wp redis enable` (with WP-CLI: `sudo cipi package install wp-cli`). `object off` and the status of an object cache that is off had the same fault with *Disable Object Cache*, which is not shown there: they now give `sudo cipi app run <app> wp redis disable`, then `object off` once more, and say to delete a committed `object-cache.php` from the repository. Classic WordPress sees the same text as before.
- **A page with an encoded address stayed in the page cache after a purge.** The address of a page in Cyrillic, Greek or Arabic, or with an accent, can be written two ways: `/%d0%bf…/`, as WordPress writes its links, and `/%D0%BF…/`, as a browser sends it when the letters are typed. They are one address, and nginx keeps two copies. A purge deleted the copy written as the purge named it, and visitors of the other went on seeing the old page until it expired. `cipi cache <app> purge` and `cipi-cache-clear`, which the WordPress plugin and the PHP package call, now delete both, for a page, a prefix (`/tag/…/*`) and a URL. Only the case of the codes is ignored: `/A/` is still not `/a/`, and `%2F` is not `/`. Nothing to do on update.
- **Page cache: the clicks of Google Ads are served from the cache.** Google Ads adds `gad_source` and `gad_campaignid` to the address of the landing page, next to `gclid` or `gbraid`. Cipi did not know them, and one parameter it does not know keeps the whole link out of the cache: every one of those clicks reached PHP. `gad_*` is now a tracking parameter, as `utm_*` is, and so are `gclsrc` (Search Ads 360), `ScCid` (Snapchat), `rdt_cid` (Reddit), `ndclid` (Nextdoor), `tblci` (Taboola), `dicbo` (Outbrain), `ysclid` (Yandex), `ttcid` and `vmcid` (TikTok and Yahoo, through Campaign Manager 360), `ef_id` and `s_kwcid` (Adobe Advertising). A link made of tracking parameters only shares one copy of the page, kept apart from the page without parameters. With any other parameter (`?color=red&gclid=…`) PHP answers, as before. (#685)
  - On update, a migration writes the rules again, for the server and for the apps with parameters of their own (`cipi cache <app> params`). nginx is tested first; refused, everything goes back as it was. The cached pages stay.
  - A landing page that reads one of these parameters in PHP, to write it in a form for example, now gets the first click's value for everyone, as it already did for `gclid`: keep it out with `cipi cache <app> exclude add '/landing/'`.
- **An active firewall could look off.** `cipi ssh port`, `cipi nginx real-ip lock` and the metadata guard of `cipi aws` ask UFW whether it is active, and stopped listening at the first line of its answer. A UFW still writing its rules then counted as a failure: *UFW is not active*, with nothing done, or a new SSH port not opened in the firewall. They now hear it out.

Everything here but `cipi link`, root of MariaDB and the firewall comes from what [davideprevosto](https://github.com/davideprevosto) reported and sent.
### Tests

- `tests/verify-ssh-port.sh`: its sshd closed a port a moment after the reload was over, and the next check could find it still open. It stopped the release of 6.3.1 once. Two more checks: a UFW that is slow to say its rules.
- `tests/verify-db-root-tunnel.sh` (new, 13 checks).
- `tests/verify-link.sh` (new, 49 checks), with a link, its code and its contents in `tests/fixtures/desktop-link.json` for whoever reads the format.
- `tests/verify-wp-network.sh` (new, 26 checks, with a real nginx where there is one), `tests/verify-cache-app-rules.sh` (new, 35 checks), `tests/verify-sync-custom.sh` (new, 41 checks), `tests/verify-6.4.0-issues.sh` (new, 20 checks).
- `tests/verify-object-cache-bedrock.sh`: 23 more checks: the plugin's name for each repository, and the commands that enable and disable it, on Bedrock and Radicle; the text for classic WordPress, word for word.
- `tests/verify-cache-purge-encoded.sh` (18 checks, 16 without nginx): each way to write an address, purged by each other; a prefix, a URL, the helper WordPress calls; what is still another page; another app's cache left alone. With an nginx installed, its own two copies.
- `tests/verify-cache-except.sh`: 28 checks. `verify-5.20.1.sh` lists the new fields of `--status`.
- `tests/verify-cache-ad-params.sh`: the links of each platform on Cipi's own maps, what must still reach PHP, and the migration.

## [6.3.1] — 2027-01-02

### Fixed

- **A new server on Ubuntu 24.04 got MariaDB 10.11, not 11.4, and Moodle could not be installed on it.** `dlm.mariadb.com` answers with a redirect to the file, and Cipi, which looks there for the packages of this Ubuntu, read it as "not published": `setup.sh` and `cipi db install mariadb` took the one of the Ubuntu archive. Moodle 5.3 asks for 11.4, and `cipi marketplace install moodle` stopped at its database. The redirect is followed now. Ubuntu 26.04 is as before.
  - **On a server with MariaDB 11.4, the same check removed MariaDB.org's repository**, at `cipi db upgrade` and so at the nightly `cipi autoupdate`: its patches stopped coming. The next one puts the repository back.
  - **A server that has 10.11 stays on it.** `cipi db upgrade` is for patches: it no longer adds MariaDB.org's repository to a server whose MariaDB is the Ubuntu archive's, where a patch would have been a move to 11.4 in the night. Nor does a `cipi db switch` that goes back.
- **Jirafeau, from the marketplace, had no style.** Its style sheets are PHP files, and they were not among the ones its vhost runs: `media/courgette/style.css.php` answered 404, and the page was plain text. They are in the list now. The update adds them to a Jirafeau that is there, unless its list was changed with `cipi php entry`. With another style in its settings, name its `media/<style>/style.css.php` in `cipi php entry <app>`.

### Tests

- `tests/verify-mariadb-source.sh` (new, 16 checks) and 6 more in `tests/verify-marketplace.sh`.

## [6.3.0] — 2026-12-31

### Added

- **`cipi marketplace`: ready-made applications, installed and configured.** `cipi app create` makes an app and stops there: the repository, the first deploy, the settings, the first account and the tools on the server are yours. For twenty-six applications Cipi now does those too. `cipi marketplace` lists them, `cipi marketplace show <id>` says what one is for and what it needs, `cipi marketplace install <id> --domain=<domain>` installs it. The same menu is the last App type of `cipi app create`, at a terminal.
  - Boogle, BookStack, Checkin, Flarum, FreeScout, Grocy, Hackly, IndieStats, Jirafeau, Kanboard, Kimai, Matomo, MediaWiki, Moodle, Newsletter, osTicket, PHP Server Monitor, phpMyAdmin, phpMyFAQ, PrivateBin, Roundcube, Shlink, SnappyMail, Snipe-IT, Tiny File Manager, WordPress.
  - WordPress comes in its current version, with its database, administrator, permalinks and a real cron, the page cache of Cipi with its plugin, and the object cache in a Valkey of its own.
  - **Each is set up as its project asks.** The cron of the ones that need one, the folders the web must not serve refused by nginx, the files people upload kept in `~/shared`, the installer closed or removed. After the first certificate the applications that keep their own address in their settings are moved to `https://`.
  - Updates: `cipi deploy <app>` for the ones that come from their public repository, `cipi wp <app> update` for WordPress, `cipi marketplace update <app>` for the others, which keep their settings, their files and the plugins you added.
  - **What is added to the server is said before, and asked.** The scanners of Hackly (Nmap, Gitleaks, Nuclei, OWASP ZAP with a Java runtime, Nikto, WPScan, Trivy, Semgrep, Checkov), Node.js, WP-CLI, a PHP version: each with a line on what it is for, and whether it is there already. Without a terminal nothing is installed unless `--yes`.
  - **The PHP is the server's own when the application runs on it,** else the newest installed that it takes, else the newest it takes, installed after your yes. Twenty-three run on 8.6; Grocy needs 8.5, Snipe-IT 8.5 or earlier, osTicket 8.4 or earlier.
  - **Username and password.** Each application leaves with one administrator: `admin`, or `admin@<domain>`, unless `--admin-user=` or `--admin-email=` say otherwise. Its password is made by Cipi and printed once, or given with `--admin-password-stdin`. An account the project ships with (BookStack's, Grocy's) is replaced. `cipi marketplace password <app>` sets a new one. phpMyAdmin has a password asked by nginx in front of it, and root cannot sign in.
  - **Four have no such account.** Jirafeau has one password, for sending files and for its administration. Shlink has an API key and no pages of its own. Roundcube asks for `--imap-host=` and `--smtp-host=`, and people sign in with their own mailbox. PrivateBin has nobody to sign in: whoever opens it can write, and only over HTTPS.
  - PHP Server Monitor comes from its development branch, with its libraries brought up to date: its last release is from 2020 and does not run on a supported PHP.
  - The database is a new one on this server, SQLite where there is no database server and the application runs on it, or one elsewhere (`--db-host=`), as for any app. `show` says which ones need MySQL or MariaDB, and which need no database.
  - The list is closed: open source, maintained, and installable without containers. An app from it is an app like the others: backups, SSL, `cipi app delete`.
  - From the panel too, with the API 1.67.0.
- **An app whose database is elsewhere, from `cipi app create`.** On a managed database, Amazon RDS or another server: `--db-host=`, with `--db-port=`, `--db-name=`, `--db-user=`, `--db-password=` (or `--db-password-stdin`, which no local user can read in the process list) and `--engine=mariadb|pgsql`. For Laravel, WordPress, Symfony, Laravel Rust and Laravel Go, on any server. Cipi connects with that login before it makes anything: a wrong password, a firewall or a database that is not there is said then, with the address to let in, and nothing is created (`--db-no-check` goes on all the same). The `.env` is written for it. `--db-ssl-ca=` is for a Laravel app on a MySQL that wants TLS.
- **`cipi app create --sqlite`**: a Laravel, Symfony, Laravel Rust or Laravel Go app on SQLite, in a file in `~/shared` that every release finds.
- **On a server without a database server, the cache of a new Laravel app is on Redis** (`CACHE_STORE=redis`), on the app's own Valkey. In the database it was a trip to another server, or a lock on the one SQLite file, for each read. Its keys have a prefix of the app's own (`CACHE_PREFIX=<app>-cache-`). Sessions and queues stay in the database. With a database server here nothing changes.
- **SQLite apps are in the backups.** A backup profile that takes databases takes theirs, in `databases/sqlite/<app>.sqlite.gz`: a copy made by SQLite, whole while the app writes. `cipi db backup <app>`, `cipi db restore <app> <file>`, the pre-deploy snapshot, `cipi app clone --with-db`, `cipi preview` and `cipi sync --with-db` do the same.
- **`cipi worker redis enable <app>`: the queues of a Laravel app on Redis, in one command.** It was Horizon, which is a package the app has to require, or a recipe by hand. `QUEUE_CONNECTION=redis` in the `.env` was not enough: Cipi writes `queue:work database` on the workers' command line, and that wins, so the jobs went to Redis and no worker read them. Supervisor's file changed by hand was back on the database the next time Cipi wrote the worker (`cipi app limits`, `cipi.yml`). The command sets `QUEUE_CONNECTION`, makes the cached config again, moves every worker with its processes, tries and times, and remembers it: a worker added later is on Redis too.
  - The app is asked first whether its Redis works. When it does not, the reason is printed and nothing is changed. The Redis is the one of the `.env`: the app's own Valkey, the server's, or one elsewhere. A `.env` that names none gets the server's.
  - Jobs queued before stay where they were. The command counts them and prints the one that runs them.
  - `cipi worker redis disable <app>` goes back to the database. `cipi worker redis status <app>` says what the `.env` and each worker read, and how many jobs wait.
  - Not for an app with Horizon, which is on Redis already, nor with its queues on SQS. Two apps on the server's Valkey with the same key prefix would run each other's jobs: refused, with the way out (`cipi valkey isolate`).
  - From the shell only. An app that was moved by hand: run `enable` once, and it stays.
- **`cipi cache <app> store redis|file|database`: where a Laravel app keeps its own cache, in one command.** What it writes with `Cache::remember()`, not the pages of nginx. It was `CACHE_STORE` by hand in the `.env`, then `config:cache`, then the workers and Octane: with one of the three forgotten, the site wrote to one cache and the workers read another. The command does all of it, and `cipi cache <app> store` says where the cache is (`--json`).
  - The app is asked first: which variable its config reads (`CACHE_STORE`, or `CACHE_DRIVER` before Laravel 11), and whether something put in the new store comes back. When it does not, the reason is printed and nothing is changed: a Valkey that is down, a password that is wrong, a cache table that is not there.
  - On the server's Valkey the keys get a prefix of the app's own, `CACHE_PREFIX=<app>-cache-`, unless the `.env` has one. A `.env` that names no Redis gets the server's.
  - An app keeps its cache where it is until you run the command. It starts empty in its new place. The one on file or in the database stays where it was: the command prints how to delete it.
  - Refused for WordPress, which has `cipi cache <app> object`, and for an app with its cache on ElastiCache (`cipi aws cache <app> off` first).
- `cipi app status` says when `QUEUE_CONNECTION` and the workers name different connections, and which command ends it.

### Fixed

- **On a server without a database server, a new app was configured for one.** Installed with `DATABASE=none`, or after `cipi db uninstall … --remove`, `cipi app create` wrote `DB_HOST=127.0.0.1` and a login nobody had made in the `.env` of a Laravel app: its first deploy stopped at the migrations. The other types were refused unless `--no-db`. At a terminal Cipi now asks where the app's database is: elsewhere, with its address and login, or SQLite. Without a terminal (the panel, a script) the app has SQLite, and works. WordPress has no SQLite: it is refused before anything is made, with the flags to give.
- **`cipi db list` failed on such a server** with "No database engines installed", and the panel's Databases page with it. It says that there is no database server, and `--json` gives an empty list with `local: false`.
- **What Cipi did to "the app's database" on such a server.** `cipi app show`, `cipi app status`, `cipi app reset-db-password` and `cipi app delete` spoke of a MariaDB that was not there. They say where the data is: SQLite, or the database and its host (never the login). The entry in `apps.json` has `db_at`: `sqlite` or `external`.
- **`cipi aws database <app> on` failed on such a server** with "Could not read the version of MariaDB on this server", and `--no-copy` did not help. There is nothing to copy there: the app starts with an empty database on RDS, and the command says what fills it (`cipi deploy <app>`, or `cipi db restore <app> <file>`). RDS runs MariaDB, or PostgreSQL with `--engine=pgsql`, in the version of the client that is on the server; without that client the command says which package to install, before it makes anything. Data that is in SQLite or in a database elsewhere is not copied: the command stops and says so, and goes on with `--no-copy`. `cipi yml plan` says the same.
- **`cipi aws database <app> off` goes back to what the app had**: this server's database, its SQLite file or the one elsewhere. When the database server it was copied from has been uninstalled since, it is refused; it left the app on a database that was gone.
- **The database of an app on RDS was in no backup** when this server had no database of that name: a backup profile made its list from this server's engines. It is dumped from RDS now, and so are `cipi db backup <app>`, `cipi db restore <app> <file>` and the pre-deploy snapshot.
- **A clone or a preview took its app's `CACHE_PREFIX`**, and on the shared Valkey a preview had the cache keys of its app, or of another preview: one read what the other had cached. With the cache on Redis each now has a prefix of its own.
- **`cipi app env` opened nano whatever `$EDITOR` said**: sudo drops the variable. It is kept now, for the `cipi` user alone, and `cipi app env`, `cipi auth edit` and `cipi nginx edit` open the editor it names. nano is for when it is not set, or names a program that is not on the server. Set it in `~/.profile` or `~/.bashrc` of the `cipi` user: `export EDITOR=vim`. The editor of `cipi nginx edit` runs as the user who typed the command, no longer as root.
- **After `cipi worker horizon disable`, new jobs waited for good.** Horizon needs `QUEUE_CONNECTION=redis`, and the worker that took its place read the database. It reads Redis now when the `.env` says so. An app that is in that state today: `cipi worker redis enable <app>`.
- **A clone or a preview of an app with its queues on Redis had jobs that nothing ran, or that the app itself ran.** `QUEUE_CONNECTION=redis` was copied with the `.env`, while the worker of the copy reads the database; on the server's shared Valkey a preview has the key prefix of its app. A new clone or preview keeps `database`. To have it on Redis: `cipi worker redis enable <name>`.
- **A server's API could be installed twice, under two names, with one copy never updated.** The API is `cipi/api` on Packagist, and that is all Cipi asks for. Until December 2026 Packagist also had `cipi-sh/api`, made from the same repository. On a server where somebody had required that one by hand, or where `andreapollastri/cipi-api`, the name up to 4.2.5, was still there, Composer put `cipi/api` next to it: the same classes twice, one of them old. `cipi api update`, which runs every night, and `cipi api upgrade` now take the other name off first. A server that has only `cipi/api` sees no difference.

### On update

- On a server without a database server, migration 6.3.0 looks at the apps that are there. A Laravel app that was never deployed and has the `.env` Cipi wrote goes to SQLite, with its cache on Redis as a new app's: `cipi deploy <app>` then works. One that you pointed at another server, or at SQLite, is as it was, and Cipi notes where its data is. One that is live and still names `127.0.0.1` is not touched: the update names it, with the command. Where something of yours listens on port 3306 or 5432, no `.env` is changed.
- On a server with MariaDB, MySQL or PostgreSQL nothing changes: `cipi app create` makes the app's database there and asks nothing more.
- If `EDITOR` is set for the `cipi` user, `cipi app env` opens it from now on.

### Tests

- `tests/verify-marketplace.sh` (66 checks): the catalogue, whole; what is refused before anything is made; an application, its database, its first deploy and its administrator; the files of a release, and one with the wrong checksum; an update, with the settings and the plugins added since kept; the administrator's password in no log and on no command line. `cipi app create` runs for real on a copy of `lib/`. Each of the twenty-six was also installed on Ubuntu 24.04, and used: signed in to with a browser, except Roundcube, which had no mail server there; a text written and read back in PrivateBin, a file sent with Jirafeau, a link made with Shlink.
- `tests/verify-no-database-server.sh` (87): `cipi app create` run for real on a copy of `lib/`, for each type, on SQLite, on a database elsewhere and at a terminal; what a login that does not open says, and that it leaves nothing behind; the password in no log and on no command line; show, status, snapshot, backup, restore, clone, preview and sync; where the cache is; migration 6.3.0 on six apps, twice.
- `tests/verify-aws-data-flow.sh` (103, 21 new): `cipi aws database` on a server without a database server, for an app with no data, one in SQLite, one elsewhere and a WordPress; its backups and snapshot from RDS; `off` for each.
- `tests/verify-editor.sh` (16): the editor `$EDITOR` names, with its options, as the app's user; nano without it; the sudoers file.
- `tests/verify-db-uninstall.sh`: a Laravel app on a server without a database server is no longer pointed at one.
- `tests/verify-5.6.0.sh`: the order of the questions of `cipi app create` is looked for in `app_create`; its line leaves `tests/known-failures.txt`.
- `tests/verify-5.25.0-server.sh`: `EDITOR` is the one word the installer adds to the sudoers file of 5.24.0. The check compares with a commit that a clone may not have, and is skipped there.
- `tests/verify-worker-redis.sh` (44 checks): the workers, the `.env` and the cached config moved to Redis and back, a worker written later, the jobs left behind, nothing changed when Redis, the config cache or the jobs table do not work, every place a Redis can be, the apps it is not for, Horizon switched off, clones and previews.
- `tests/verify-cache-store.sh` (36 checks): the cache of a Laravel app moved to Redis, file and database, on a real PHP; an app never deployed, one on Laravel 10, a Redis of its own and one elsewhere; nothing changed when the store, the Valkey, the cache table or the config cache do not work; the apps it is not for.
- `tests/verify-panel-releases.sh` (27 checks): the other names are taken off before `cipi/api` goes in, nothing is taken off where there is only `cipi/api`, and every Composer command of the core for the API names `cipi/api`.

## [6.2.0] — 2026-12-28

### Added

- **A custom PHP app has a Git webhook, on the server's domain.** Made with a repository while the server has its domain (`cipi server domain set *.example.com`), `cipi app create --custom` now does what it does for every other type: `https://webhooks.example.com/<app>`, a secret, the webhook on GitHub, GitLab, Bitbucket or Azure DevOps when their token is saved, and the deploy trigger in the app's crontab. A push runs `cipi deploy <app>`. Without a provider token the summary gives the URL and the secret to add by hand.
  - A custom app that was there before: `cipi app webhook auto <app> on`. What is in its crontab stays. `cipi server domain set` names the ones it applies to.
  - An app made over SFTP gets it with its first repository (`cipi app edit <app> --repository=…`).
  - `cipi server domain remove` takes those webhooks off the provider and says so; the secret stays, and they are back with the next domain.
- **Cipi recommends a domain for the server, wherever a webhook is.** On an app's own domain a webhook depends on that app: `cipi/agent` in the release of a Laravel app, the DNS record, the certificate, the basic auth. On the server's domain it depends on none of them. `cipi app create`, `cipi app webhook show`, `cipi deploy <app> --webhook`, `cipi server domain`, `cipi status` and the install say it, with the command, until the server has one. Best a domain that no app uses.
- `cipi app webhook show <app> --json` has `can_enable`: the app has no webhook, and `auto on` gives it one.
- **Hub in `cipi git`: a repository on your own Git host, set up as one on GitHub.** [Hub](https://hub.web.ap.it) is a Git platform you host yourself. `cipi git hub-url https://hub.example.com` and `cipi git hub-token <token>` connect the server once; from then on `cipi app create --repository=https://hub.example.com/git/<project>/<repository>.git` asks Hub for what the app needs, for every type of app, and `cipi app edit --repository`, `cipi git refresh`, `cipi git check` and `cipi app delete` do with it what they do with the other providers. It needs a Hub with the API (Settings → Access tokens, *Use the API too*).
  - Hub speaks HTTPS, not SSH, so the app gets a **deploy token** in the place of the deploy key: `cipi:<app>`, which reads that repository and nothing else. It is in `~/.cipi/git-credentials` (600, the app user's), and Git sends it for that repository only. The server's token stays with Cipi.
  - `cipi git refresh` gives the app a new token before the old one goes: one that fails leaves the app reading its repository.
  - Without a token of Hub's on the server: `cipi git hub-deploy-token <app> <token>`, with a deploy token made by hand. One that does not read the repository is refused, and the app keeps the one it has.
  - `cipi git hub-token` asks Hub before it saves: a token for Git only, or a mistyped one, is refused there and then.
  - `cipi app deploy-key` says that the key is not what reads the repository; `--json` has `reads_with` (`key` or `token`). `cipi sync` takes the token along with the SSH keys. The deploys that a push to Hub starts are `hub` in the deploy log and in the audit. The setup offers Hub with the other providers.
- **A new server can be installed without a database server.** The installer put MariaDB on every machine, also where the apps read their databases somewhere else: it took memory and patches until `cipi db uninstall mariadb --remove`. It now asks, before it installs anything:
  - **MariaDB**, the default: as before. Enter keeps it, and so does an install without a terminal.
  - **None**: the databases are elsewhere — a managed database (Amazon RDS and the like), another server, or one managed with [Mario](https://mario.web.ap.it).

  `DATABASE=none` in the environment answers the question: `wget -O - https://cipi.sh/setup.sh | DATABASE=none bash`. A value that is neither `mariadb` nor `none` stops the installer before it changes anything.

  With none, the server is as `cipi db uninstall mariadb --remove` leaves it: the command-line client is there (`schema:dump`, `cipi aws database`), nothing listens on port 3306, the monitor does not look for it, and `cipi app create` makes a Laravel app without a database, with the `DB_*` lines of its `.env` to fill in. `cipi db install mariadb` puts a server there later, `cipi db install pgsql` PostgreSQL alone.

### Fixed

- **A custom PHP app was given a webhook that does not exist.** Cipi named `https://<domain>/cipi/webhook` for it, the address of `cipi/agent`, a Laravel package: a push there got a 404 and nothing deployed. The summary of the panel showed it for every new custom app. Without a server domain there is now no URL, and `cipi app webhook show`, `cipi app show` and the summary of `cipi app create` say why and what to do. The panel shows the same with the next cipi/api.
- **`cipi app edit <app> --repository=…` on a custom app** said that the webhook was missing and to fix the token, with a token that was right. It had no webhook to add.
- **The summary of a custom app on somebody else's public repository** asked for a deploy key that such an app does not need.
- **The summary of a custom app whose deploy key the provider refused** did not say so, nor why: only "add it to the repository". It says what the provider answered, as for the other types.
- **PostgreSQL installed on a server with no database server was not its default engine.** The default went on naming MariaDB, which was not there: `cipi db create` and `cipi app create` stopped with "MariaDB is not installed" until `cipi db default pgsql`. The first engine installed on such a server is now its default, and the command says so. A default that is installed is not touched.
- **`cipi disk db` said that MariaDB did not answer** on a server where it had been removed on purpose. It no longer lists it.

### On update

- Nothing changes by itself. A custom app from before does not start to deploy on a push because of the update, or because the server gets a domain: it does with `cipi app webhook auto <app> on`.
- If you added `https://<domain>/cipi/webhook` by hand to the repository of a custom app, remove it: it never answered.
- Nothing changes on a server that is already installed: the question is the installer's.

### Tests

- `tests/verify-webhook-custom.sh` (44): the URL and the reason with and without a server domain; `cipi app create --custom`, run for real on a copy of `lib/`; an app from before turned on, with its crontab kept; the domain removed and set again; a provider that refuses, and none; where the recommendation is and is not.
- `tests/verify-git-hub.sh` (53): which addresses are Hub's; the four commands; `cipi app create` run for real against an API like Hub's, with Git asked which password it would send, and for which repository; refresh, with a token that expired or may not manage the repository; a repository changed, an app deleted; by hand, without a token; the deploy key; sync; a push signed by Hub.
- `tests/verify-app-summary-repo-access.sh` (14): a repository on Hub that cannot be read is about the deploy token, not the key.
- `tests/verify-5.24.0.sh` no longer wants `/cipi/webhook` for a custom app.
- `tests/verify-setup-database.sh` (37): the question on a terminal, without one and from the environment; the plan, the summary and the credentials for each answer; what is installed and what `server.json` says, on a new machine and when the installer runs again; then, from that state, the engines, the monitor's services, `cipi disk db`, MariaDB or PostgreSQL installed later and which of them is the default.

## [6.1.0] — 2026-12-23

**What the panel may do to the server itself is now yours to decide** (cipi-sh/gui#50, proposed by [donniewr](https://github.com/donniewr)). The panel can add an SSH key to the `cipi` user, send an app to another server, join a mesh network, change where backups go: each of them is a way into the server that stays after the panel is closed. A stolen session, or a token with those abilities, was enough. `cipi api access-commands` turns them off for the panel. They are off on a panel you install from now on.

### Added

- **`sudo cipi api access-commands on|off`** — what a panel may run to give access to the server. Off, the panel's sudoers do not have those commands, and the commands refuse the panel themselves:
  - `cipi ssh add`, `cipi sync trust`, `cipi sync push`;
  - `cipi zt tailscale enable`, `cipi zt tailscale ssh enable`, `cipi zt netbird enable`;
  - `cipi backup destination add|edit|remove`, `cipi backup sftp add|edit|remove`, `cipi backup configure` with a bucket, `cipi backup key show`;
  - `cipi self-update policy` and `cipi api ip-whitelist` where they make things less strict: the signature check off, a shorter delay, an address let in. Stricter stays the panel's.

  From a shell of the server nothing changes, whatever the switch says. It is changed from that shell only: `--yes` to turn it on without a terminal, `--json` to read it.
- **`cipi api <domain> --allow-ips=203.0.113.7,10.0.0.0/8`** — who may call the API, from the first minute. In a terminal the install asks; Enter is everyone, as before. An address that is not one stops it before anything is installed. The summary, and `cipi api status`, say who may call and what the panel may do.

### Fixed

- **The panel and the API did not open through the Cloudflare tunnel.** `cipi zt hostname add --gui` and `--api` put them on the tunnel, and the browser said that the page redirected too many times. The tunnel asks nginx on port 80 for what the visitor asked over HTTPS, and there the vhost that certbot leaves sends everybody to HTTPS: to the same address, again. Installed with `--no-ssl` they opened, but PHP took the page for an `http://` one. On the tunnel, port 80 now serves what comes from Cloudflare over HTTPS, and says so to PHP. Who comes over `http://`, or around Cloudflare, is still sent to HTTPS.
  - `cipi zt hostname remove`, `cipi zt disable` and `cipi zt replica leave` put the redirect back, and `cipi zt replica join` takes it off on the server that joins. `cipi gui ssl` and `cipi api ssl`, with Let's Encrypt or a certificate of your own, do not bring it back while the name is on the tunnel.
- **On the Cloudflare tunnel every visitor was 127.0.0.1.** The tunnel's requests come from cloudflared, on the server itself, and nginx took the visitor's address only from what came from Cloudflare's own addresses. The logs showed one visitor; the shield's rate limits counted everybody as one, and its IP rules, fail2ban and CrowdSec had nobody to act on; an API with an IP whitelist refused the panel, and the limit on the panel's sign-ins was one for all. PHP-FPM's status page of the API, for the server alone, could be read through the tunnel. What is on the tunnel, apps, panel and API, now sees the address Cloudflare gives.
  - Only those: nginx believes 127.0.0.1 in their vhosts and in no other, because any process of the server could claim an address there. An app that is not on the tunnel, or the API off it, does not change. `/etc/nginx/cipi-tunnel-realip.conf` is written again every night with Cloudflare's ranges.
  - An app whose own directives (`cipi nginx edit <app>`) set `real_ip_header` or `set_real_ip_from` keeps them.
  - A ban in the firewall still does not stop who comes through the tunnel: block them at Cloudflare, or with `cipi shield <app>`.
- **An app with a certificate looped the same way after `cipi zt hostname add <app>`**, until something else wrote its vhost: an alias, a certificate, the page cache. It is written at once now, and once more when the app leaves the tunnel.
- **`cipi zt lock http` could close the API off.** It closes 80/443 to everyone when nothing needs them, and it did not look at the API: one that was not on the tunnel could be reached by nobody. It counts, and the command names what is not on the tunnel. `cipi zt lockdown` was not affected: it puts the API on the tunnel first.
- **`cipi api move` and `cipi api remove` on the tunnel** are refused with the command to run first, as the panel's have been since 5.7.0. The new name was on no tunnel, and with 80/443 closed the API was gone.
- **Warming did nothing after a purge from WordPress** (cache-wp #26, reported by [davideprevosto](https://github.com/davideprevosto)). `cipi cache <app> warm on` has been there since 6.0.0, and it worked after a deploy, `cipi cache <app> clear` and `cipi cache <app> purge`. A site purges from its own user through `/usr/local/bin/cipi-cache-clear`, and that command never looked at the setting: after a post was saved, the first visitor of each page waited for PHP. It warms now, for the WordPress plugin, for cipi/cache-php and for a script of the app's own.

### Changed

- **A change of channels or triggers is told to the channels first.** `cipi notification` and `cipi smtp` send one notice, with who made the change, to every channel that is on before it — whatever that channel takes and whichever trigger is off. One notice for each command; one that is refused sends none.
- **Three things now have a notification**, in the category Security: another server's key trusted (`sync_trust`), the update policy (`self_update_policy`), the API's IP whitelist and the switch above (`api_access`).
- **Warming asks for a little more, and never twice at the same time.** After a purge of `/category/news/*` the page `/category/news/` is asked for as well; before, a section was skipped. A page of another site of a WordPress network is asked for by its own name. An app on the Cloudflare tunnel is asked for on port 80, as its visitors are: on 443 its pages were cached for nobody. Each app has one warmer and one queue: fifty posts saved one after the other name the home page once, and no more pages wait than the app's `--max`.

### On update

- **A panel that is already installed keeps the access commands on**: Transfer and SSH keys go on working from it. `cipi pending`, `cipi status` and the weekly mail ask you to choose until you do: `sudo cipi api access-commands off`, or `on` to keep them and end the notice. Turn them off unless you use them from the panel, and look at what is there: `sudo cipi ssh list`, `sudo cipi backup status`.
- A server without a panel: nothing changes.
- An app with `warm on`: a purge from WordPress now warms, as the setting says. With warming off nothing changes.
- **Migration 6.1.0 writes again the vhost of what is on the Cloudflare tunnel**: the panel, the API and the apps. Same certificate; one that nginx refuses stays as it was. From then on the shield's limits and IP rules there count each visitor: look at them if they were set by trial while everybody was one. The firewall is not touched: if `cipi zt lock http` closed the API off, `cipi zt hostname add --api` brings it back.
- With cipi/api older than 1.65.0 the panel shows sudo's refusal instead of the command to run on the server. It updates itself the same night.

### Tests

- `tests/verify-panel-access.sh` (105): a new panel, the update, the last panel removed; the sudoers with the switch on and off; every command refused to `www-data` and not to a shell, with nothing changed; stricter and looser for the update policy and the whitelist; the switch from the panel, with no terminal, with sudoers that `visudo` refuses; a file that is neither `on` nor `off`; each change of channels and triggers as the channels received it; `--allow-ips=`.
- `verify-5.9.0`, `verify-5.11.2`, `verify-5.18.0` and `verify-5.19.0` test the panel with the access commands on.
- `tests/verify-cache-params-warm.sh` (53, was 39): the purges the plugin sends, behind a real nginx; every page purged; warming off; the queue, with a warmer at work, a second one, more pages than `--max`, and warming turned off meanwhile.
- `tests/verify-zt-vhosts.sh` (59): the panel, the API and apps joining the tunnel and leaving it, a certificate installed meanwhile, nginx that refuses, the lock with and without the API, the migration twice; and a real nginx asked as the tunnel asks, in front of a FastCGI server that says what PHP is told: who the visitor is, on the tunnel and off it.

## [6.0.5] — 2026-12-22

### Added

- **The page cache says why a request skipped it** (#647, asked by Davide Prevosto). `X-Cache-Status: BYPASS` did not say which rule kept a page out. Next to it there is now `X-Cache-Skip`: `auth`, `cookie` (Cipi's own or one the app named), `uri`, `exclude` or `args`, the first that applies, so `curl -I` answers "why is this page never a HIT". It is the rule's name and never the cookie's or the path's: every visitor receives the header. A hit, a miss and a static file do not have it. The other half of #647, an app that changes its own rules through sudo, is not here: an app's user could make nginx reload at will.
- **A database's dump can be downloaded from the panel** (#642, asked by svenniwolik), with cipi/api 1.64 and panel 5.3. `cipi db read-dump <file>` prints a dump of `cipi db backup` for the API, which cannot read their folder: it takes a file's name and never a path, follows no link, and writes each read in the ledger (`cipi audit`).
- **`dbs-download`, an ability full access does not cover.** A copy of a whole database leaves the server, so the tokens that exist today cannot do it, `*` included. The checklist of `cipi api token create` starts with it off, and a token made without a terminal does not get it. To have both: `cipi api token create --name=panel --full-access --abilities=dbs-download`.

### Changed

- **The API and the panel are installed and updated from releases alone.** The panel was the tip of `main` of cipi-sh/gui: what was merged there reached every panel the same night, released or not. Now `cipi gui <domain>`, `cipi gui update`, `cipi gui upgrade` and the nightly update take the highest tag `X.Y.Z` (no `-rc`, no `-beta`), and Composer knows the package by that number instead of `dev-main`. The API was Packagist's release already, but for a server with a copy in `/opt/cipi/cipi-api`, left there by the first versions of `setup.sh`: that copy was installed in its place, every night. It is no longer read. When GitHub or Packagist do not answer, both stay as they are.
- `cipi api upgrade` stops before it replaces the API when the package could not be installed. It went on, and put a Laravel without the API in its place.

On update: migration 6.0.5 gives the new header to the apps whose page cache is on, one line in the vhost and a map in the zone; what is cached does not change. The panel goes from the tip of `main` to its latest release, and its Composer's `minimum-stability` from `dev` back to `stable`. No token changes.

### Development

- **`latest` moves by itself.** Once `ci` is green on the commit a release's tag names, `.github/workflows/latest.yml` takes `latest` there, and servers install it that night; a pull request `master` → `latest` is needed no more. A commit that is not a release moves nothing, and a release whose tests fail stays off the servers until they pass. Actions → latest → Run workflow does it by hand.

### Tests

- `tests/verify-cache-why.sh` (34): the map, a real nginx asked for each reason, and the migration, from the files of 6.0.4 to the ones Cipi writes now, byte for byte, twice, with an nginx that refuses and a vhost that is a link.
- `tests/verify-db-download.sh` (22): the bytes as they are, 21 names that are refused, the checklist and the flags of a token.
- `tests/verify-panel-releases.sh` (22): which tag is the latest, what Composer is asked for, GitHub silent, a package that is not a release.
- `tests/verify-release-latest.sh` (15): `latest` after a green release, a commit that is not one, a red one, more work on `master` after the tag.

## [6.0.4] — 2026-12-22

### Changed

- **The installer runs on Ubuntu 24.04 LTS and 26.04 LTS only.** Those are the two releases Cipi is built and tested on, and the only two the README and cipi.sh name. Since 4.6.5 `setup.sh` has let any later one through without a word, and there it stopped halfway, because the repositories it takes packages from do not cover the interim releases. In December 2026: 25.04 and 25.10 have no PHP 8.5 or 8.6, so it stopped after SSH, nginx and MariaDB were set up; 26.10 has no nginx.org repository, so it stopped after SSH; 24.10 is no longer in Ubuntu's main archive. On any other release `setup.sh` now ends with an error at its first step, before it changes anything, and says which release to use.

Nothing to do on update: a server that already runs Cipi is not checked, whatever its Ubuntu.

### Notes

- **A contribution the changelog left out.** Davide Prevosto's pull request #594 (`25bc6dc`, merged on 2026-12-03) made the summary of `cipi app create` go on when the deploy key cannot read the repository yet, rather than stop. Thank you, Davide.

### Tests

- `tests/verify-setup-ubuntu.sh` (13): 24.04 and 26.04 go on; 22.04, 23.10, 24.10, 25.04, 25.10, 26.10, 28.04 and a server with no version are refused, with the reason left on the screen, and the check runs before any step that changes the server. `tests/verify-5.5.0.sh` expected 24.10 to pass: it now expects the error.

## [6.0.3] — 2026-12-21

**The nightly sweep of orphan app users no longer touches accounts that are not apps** (#653). After every self-update (every night at 03:50) and every `cipi app delete`, Cipi removes the Linux users of apps that `apps.json` no longer lists. It could take a person's account for one of them.

### Fixed

- **Self-update could delete a person's account, home included.** The sweep counted as an app user any account under `/home` that was not in `apps.json` and had a `~/.ssh/id_ed25519` key, a `~/.deployer` folder or an Nginx vhost of the same name. An administrator who had made an Ed25519 key on the server (`ssh-keygen -t ed25519`, the default of the guides) lost the account and the home at the next nightly update. Only an app user is removed now: an existing user in the `cipi-apps` group, which Cipi gives every app user it creates and nothing else on a server is in. Each removal is written to `/var/log/cipi/cipi.log` before it happens.
- **An `apps.json` that could not be read made every app look like an orphan.** When the list of apps could not be read or decrypted (a lost vault key: the next `cipi` command makes a new one, and the old file no longer decrypts), the sweep went on with an empty list. Now it removes nothing, says why, and logs it. The same when `apps.json` lists no app while `cipi-apps` still has members.

Nothing to do on update: the update to 6.0.3 already runs the new sweep, because self-update loads the new libraries before it. A home left by an app deleted before 4.7.19, whose Linux user no longer exists, is no longer removed by the sweep (migration 4.7.19 removed those when it ran).

### Tests

- `tests/verify-6.0.3.sh` (22): an administrator with an Ed25519 key, the `ubuntu` user with one, a home with a `~/.deployer` folder and no account, and an orphan app user in `cipi-apps`. With `apps.json` readable, plain or encrypted, only the orphan app user is removed, and logged. With the vault key gone, with a damaged `apps.json`, with `{}` while `cipi-apps` has members: nothing is removed, and the sweep says so. On 6.0.2 the same world lost the administrator and the home with `~/.deployer` (readable `apps.json`), and every app user too (unreadable or empty `apps.json`).

## [6.0.2] — 2026-12-21

### Fixed

- **The scanner's engines could not be installed from the panel** — every one was refused with `Installing packages is never implicit: pass --yes`, and the Security scanner went on with Cipi's own checks alone. `cipi secscan tools install` and `cipi secscan <app> on --engines=…` asked `cipi package install` for each engine without the yes those commands are themselves: from a terminal it asked once per package, from the panel (no terminal) it refused. They pass it now. In a terminal, without `--yes`, the scanner asks once for all of them, with the list; a no installs nothing.
- **Balancers and the other Cipi 6 sections answered 503, "an unknown Cipi version", on a server that runs 6.0.1** (#651). The panel's API reads `/etc/cipi/version` to know what the server can do; setup and every self-update wrote it with the umask they ran under, and on a server set up with a stricter one than 022 it was root's alone — the API's fallback, `cipi version` without sudo, cannot run either (the binary is root's). The file is not a secret: setup and self-update write it 644, the API's access sweep keeps it so (`/etc/cipi` stays `root:cipi-api 750`), and the panel's sudoers let the API ask `sudo cipi version` as well (with cipi/api 1.63.2). Migration 6.0.2 makes it 644 where it is not (a link is left as it is).

### Tests

- `tests/verify-6.0.2.sh` (15): every engine asked of `cipi package` with `--yes`, as the panel's job runs it; in a terminal, asked once, and a no installs nothing; the version file written 644 by setup and self-update, kept so, `cipi version` in the panel's sudoers; the migration from 600, run again, on a link, without the file.
- `verify-secscan`, `verify-5.11.2` (the whitelist, split and checked) and `verify-5.14.0` pass as before.

## [6.0.1] — 2026-12-21

**The panel's Mailer and Disk sections no longer seem to hang.** Both read a command of the server that did its questions one after the other, and one of them had no limit.

### Fixed

- **`cipi mailer check`** could take about two minutes: the probe of port 25 waited 8 seconds for the greeting, but had no limit on connecting, and a provider that drops the port (rather than refusing it) leaves a connection waiting for the system's own timeout. Now the probe takes `MAILER_PROBE_SECS` (8) at most in all, connecting included, and says so ("no answer … in 8 s"). Everything else it asks — the name of the server, its reverse DNS, each blocklist, each domain's SPF, DKIM, DMARC and MX — is asked at the same time, each into a file of its own, and read in the same order as before: the check takes as long as its slowest question, not as long as all of them together. The public address of the server is found once, not once for the server and again for every domain.
- **`cipi disk`** and **`cipi disk db`** measured the home of every app, then every database's directory, one after the other, and asked MariaDB and PostgreSQL in turn. They measure a few at a time now (as many as the cores, from 2 to 4: the disk is shared by all of them), while the databases are asked; `cipi disk db` asks its four engines at once and prints them in the same order. The figures are the same.

### Tests

- `tests/verify-mailer-check.sh` (7): a dig that takes a second for each answer, a port 25 that accepts and says nothing, one that is closed, a relay — the check in under 6 s where 6.0.0 took 17, the rows in their order, nothing left behind.
- `tests/verify-disk-speed.sh` (6): six apps and five databases where every measure takes a second — the same figures in 4 s where 6.0.0 took 13, and 4 where it took 10 for `cipi disk db`.
- `verify-mailer` (50) and the disk checks of `verify-5.5.0` pass as before.

## [6.0.0] — 2026-12-18

**Cipi 6.** What a server in front of the public needs, and until now took another product beside Cipi: a firewall for each app with a WAF, a balancer across servers, encryption at rest, a security scanner with a register of issues, analytics, point-in-time recovery of a database, a layer that changes what an app answers. Each is a command, each is off until asked, each is in the panel API's whitelist only as far as a panel should reach. Nothing an app does today changes by updating: **every new feature is opt-in**, and the only thing the migration writes is the page cache's map for WordPress in `/wp/`.

**Security.** `cipi shield` — rate limits, IP rules, blocked paths, refused bots and a WAF (OWASP Coraza with the Core Rule Set) for each app, before PHP runs. `cipi secscan` — a Security Scanner for each app: Cipi's own checks for the kind of app (Laravel, WordPress, Symfony, PHP, Node, Rust, Go) and, when asked, Trivy, Gitleaks, Nuclei, WPScan, Nikto, Semgrep and ZAP, with reports, a register of issues and notifications. `cipi encryption` — the apps, the databases and the logs on a LUKS2 volume. `cipi ssh port` — SSH moved in two steps, so nobody is locked out. `cipi nginx real-ip` — the visitor's address behind any proxy, CDN or tunnel, not Cloudflare's alone.

**Traffic.** `cipi balancer` — one name, several servers behind it, HTTP and TCP: methods, sticky sessions, health checks, drain, canary, routes by path. `cipi optimizer` — redirects, SEO tags, any element of a page, translations and performance rules, applied by nginx from a JSON file in the app's home. `cipi traffic` and `cipi analytics` — what nginx served for each app, now and for up to 24 months.

**Mail.** `cipi mailer` — an SMTP service to send mail through, for any number of domains: sign-in with TLS on a port you choose, DKIM for each domain, and a check of everything a recipient looks at — SPF, DKIM, DMARC, reverse DNS, blocklists, port 25 out.

**Storage.** `cipi storage` — S3 object storage beside the apps (Garage), shared between them: one bucket, several apps, each with a key of its own. Quotas, scopes, lifecycle, CORS, a bucket public on a domain, the S3 API on a domain — and the buckets in a backup profile.

**Data.** `cipi db pitr` — a database as it was at any minute of the last days, into a new one beside it. `cipi db slowlog` — the slow queries, by app. `cipi wp` — WordPress' updates with a snapshot and a way back, and a link into wp-admin. `cipi docker` — auxiliary services beside the apps, on 127.0.0.1 only: presets, any image, or a Compose project of your own from Git or a file. `cipi logs forward` — the logs copied to a syslog server.

**The panel's PHP settings, the caches** (#645, #646, #647): `cipi ini` for the panel; an app's own cookies and tracking parameters for the page cache; the cache warmed after a purge or a deploy; the object cache for Bedrock and Radicle.

### Added

#### Shield and the WAF (lib/shield.sh, lib/waf)

- **`cipi shield [<app>] [--json]`**, **`cipi shield <app> harden`** (a start for its kind of app), **`rate`** (requests per second or minute from one address, on a path, by method), **`ip`** (a path only some addresses reach; addresses refused), **`block`** (paths nobody reaches), **`bots`** (AI crawlers, SEO crawlers, scanners, an empty user agent, the app's own list), **`apply '<json>'`** (the whole of it at once, as the panel sends it), **`off`**.
- **`cipi shield <app> waf on|detect|block|off|set|events|top|test|exclude|skip`** and **`cipi waf install|upgrade|status|restart|failure open|closed|uninstall`** — OWASP Coraza with the OWASP Core Rule Set, in a daemon of Cipi's own. nginx asks it for a verdict on a request and serves the request itself: the daemon is never between nginx and the app, and when it does not answer nginx goes on without it (`failure closed` to refuse instead). `detect` writes down what it would refuse, without refusing.
- Kept in `apps.json` under `shield`, written into the app's vhost whole — the maps before its server block, the rules inside it. `nginx -t` before every reload; refused, the settings and the vhost go back. Never touched by any rule: `/.well-known/acme-challenge/`, and for the WAF the routes of cipi/agent.
- The panel: everything but `cipi waf uninstall`.

#### Security Scanner (lib/secscan.sh, lib/cipi-secscan.py)

- **`cipi secscan [list]`**, **`cipi secscan <app> on|off|set|scan|status|issues|issue <code> [ack|fixed|false-positive|reopen]|report [id] [--format=text|json|md|html]|reports|errors`**, **`cipi secscan tools [status|install|update]`**, **`cipi secscan wpscan-token`**. For one app at a time: `on` is that app's.
- **Checks written for the kind of app**: Laravel (debug, `.env`, `APP_KEY`, storage, Telescope and Horizon in the open, the framework's and PHP's end of security fixes), WordPress (core, plugins and themes behind, `xmlrpc.php`, users listed, debug log, file editing), Symfony (profiler, `APP_ENV`, `APP_SECRET`), PHP, Node, Rust and Go apps — and for every app TLS, headers, cookies, what answers that should not (`.git`, backups, dumps), permissions, and what Cipi itself protects (Shield, the WAF, backups).
- **Engines, installed by `on`** (`--engines=all|standard|none`; the packages Cipi already pins and checks): Trivy and Gitleaks on the code, Nuclei and WPScan on the site (`standard`), Nikto and Semgrep (`deep`), ZAP's active scan (`pentest`). **Four profiles**: `quick` (Cipi's own checks, read-only), `standard`, `deep`, `pentest` — the last one submits forms: by hand only, with `--yes`, never by schedule.
- **A scan can only reach this server's own apps**: the engines run as an unprivileged user in a mount namespace whose `/etc/hosts` names the app's domains as 127.0.0.1, with the app's own Host and SNI. There is no target to give.
- **A register of issues** for each app (`<APP>-N`): `open`, `ack`, `fixed`, `false_positive`, with a note and a history; found again after `fixed`, it is open again; no longer found, it is closed by the scan. A grade A–F. Dependency vulnerabilities are one issue for each package, with the version to update to.
- **The app's errors, from its logs** (`errors=on`, the default): Laravel's and Symfony's logs, WordPress' debug log and nginx's error log with PHP's fatal errors are read every five minutes; the same error is one issue with a count, in the same register (category `errors`, not in the grade), closed after seven days of silence. A notification for an error never seen, or one that came back.
- **Reports** are JSON, always; `--format=md|html` for people (the HTML prints to PDF). **Schedules** (`daily|weekly|monthly`), **notifications** (`secscan_issue` and `secscan_error` urgent, `secscan_report`).

#### Encryption at rest (lib/encryption.sh)

- **`cipi encryption [status] | check | enable --size=<N>G|--device=… [--key=keyfile|passphrase] [--only=apps,db,logs] | unlock | lock | mount | passphrase | grow | finish | disable | benchmark`** — one LUKS2 volume (AES-XTS), and each place that holds data mounted from it over the path it always had: the same paths, owners, modes and ACLs. `enable` copies, checks the copy and only then puts the volume in place; the plain copies are kept until `finish`.
- The key is a file on the server's own disk (the server restarts by itself; it protects a detached volume, a snapshot, a backup) or a passphrase (after a reboot the apps wait for `unlock`; SSH, the panel and nginx are up). `/home/cipi` is never on the volume.
- The panel reads `cipi encryption status --json` and nothing else: a disk's key does not go through a panel.

#### SSH port (lib/sshport.sh)

- **`cipi ssh port [--json] | <n> [--minutes=10] | move <n> | confirm | revert | <n> --now`**, and **`SSH_PORT=<n>`** for the installer. `move <n>` is the two-step change and nothing else (one port: no `--now`, no `--minutes`) — what the panel runs. 22 stays the default. sshd answers the old port and the new one until the change is confirmed from a session that came in through the new one; unconfirmed, it goes back by itself. At the confirmation the old port is closed in sshd, the firewall, fail2ban and the Cloudflare tunnel's SSH hostname.
- The panel: the two steps only — never `--now`.

#### The visitor's address behind anything (lib/realip.sh)

- **`cipi nginx real-ip sources | cloudflare | proxy <ip|cidr>… | tunnel | fastly | bunny | cloudfront | url <https://…> | proxy-protocol <ip|cidr>… [--port=8443] | status | refresh | off`** — a load balancer or reverse proxy, a Cipi balancer, an agent on this server (ngrok, Tailscale Funnel, frp…), a CDN whose addresses are published (read every night), a list of your own, or the PROXY protocol on a port of its own. A request from anyone else keeps the address of its connection. The addresses that are believed are never banned by fail2ban or CrowdSec.

#### Balancer (lib/balancer.sh, lib/cipi-balancer.py)

- **`cipi balancer create <name> --domain=… --backends=…`** (HTTP) or **`--tcp --port=…`** (TCP, with `--proxy-protocol` and `--allow=`), **`show`**, **`backend add|set|remove`** (weight, backup, max connections), **`drain|undrain`**, **`method round-robin|least-conn|ip-hash|uri-hash|random|sticky`**, **`health`** (a request to every backend; if it would take out every one, none is), **`canary <backend> <percent>`**, **`route add|remove <path>`**, **`set`** (timeouts, body, buffering, WebSocket, retries, keepalive, TLS verification), **`domain`**, **`ssl`**, **`maintenance`**, **`stats`**, **`apply '<json>'`**, **`delete`**.
- A balancer is not an app: no user, no code, no PHP — nginx in front of other servers, with its certificate. Cipi servers with the same app on each, or anything that answers HTTP or TCP. On each backend, `cipi nginx real-ip proxy <the balancer's address>`.

#### Optimizer (lib/optimizer.sh, lib/cipi-optimizer.py, lib/optimizer)

- **`cipi optimizer <app> init|check|apply|on|off|show|preview <path>|versions|rollback|tm <lang>|missing|images`**, **`cipi optimizer engine [status|install]`**. The rules are `/home/<app>/optimizer.json`: data, never code. `apply` checks them, compiles them into a file of root's and reloads nginx; a rule nginx or the compiler refuses changes nothing.
- Four things, each on its own: **redirects** (nginx's own); **pages** (title, description, canonical, any element by a CSS selector, texts replaced, headers — rules by address, and rules inside rules); **translations** (a language is a folder in front of the address; texts are looked up in a translation memory, links follow; the texts that had none are listed); **performance** (lazy images, deferred scripts, preconnect, a critical CSS of yours inlined, `.webp`/`.avif` copies).
- Pages are rewritten inside nginx by its JavaScript module: no process more, no hop more. An answer that is not an HTML page in UTF-8, or is bigger than 3 MB, goes through byte for byte. `preview` shows a page as the app makes it and as a visitor would get it, before anything is applied.

#### Traffic, analytics, swap (lib/traffic.sh, lib/analytics.sh)

- **`cipi traffic [<app>] [--range=1h|6h|24h|7d|30d]`** — requests, bandwidth, visitors, statuses, bots, the most asked and the heaviest addresses, 404s, 5xx, a timeline, read from the access log nginx already writes; **`cipi traffic timing on|off`** adds how long each request took.
- **`cipi analytics <app> on [--retention=24] [--ip-days=30] [--anonymize] | off [--purge] | show [--range=today|…|24m | --from --to] | set | purge`**, **`cipi analytics geo update`** — for one app at a time: requests, bandwidth, statuses, unique, new and returning visitors, countries, addresses, paths, referrers, browsers, systems and devices, by hour and by day, kept up to 24 months in a database of the app's own (SQLite: one writer, the collector, once a minute). No cookie is set and no script is added: a visitor is a keyed hash of address and user agent (the key is the app's own and never leaves the server), “returning” is that hash seen again within `--returning-days`; client addresses are kept only in the daily top lists, for `--ip-days` (0: never), whole or cut to their network with `--anonymize`. Countries need DB-IP's free database (CC BY 4.0), downloaded by `geo update`.
- **`cipi swap [status] | resize <size> | off | on | swappiness <n>`**.

#### Databases (lib/pitr.sh, lib/slowlog.sh)

- **`cipi db pitr on [--days=7] | off [--restart] [--purge] | status | base [<db>] | points <db> | recover <db> --to='YYYY-MM-DD HH:MM:SS' | --ago=15m [--as=<name>] [--skip-refused]`** (MariaDB, MySQL) — the server's binary log and a base of every database each night; `recover` loads the newest base before the moment asked and replays the log on it, **always into a new database** with a user of its own. The one in use is never touched; a database that was dropped comes back the same way.
  - The replay runs as a user made for it, who can write the new database alone: a statement of the log that names a database outright (`ALTER TABLE shop.orders …`, `DROP TABLE other.t`) would be run on the one in use — it is refused and the recovery stops there, exact up to that moment (`--skip-refused` goes past such statements and lists them). The copy is not written to the binary log again; its scheduled events are disabled.
  - `on` restarts MariaDB once (MySQL writes its binary log already). The log is kept `--days` + 2 days, the bases `--days`. The panel reads, turns on and off, takes bases and recovers; `off --purge` is root's.
- **`cipi db slowlog on [--seconds=1] [--no-index] | off | status | digest [<app>] [--range=] [--top=] | clear`** — the slow query log turned on without a restart, and a digest by database and app: the shape of each query, never its values.

#### WordPress (lib/wp.sh)

- **`cipi wp [list] | <app> [status] | update [core|plugins|themes|all] [--only=] | update --db | snapshots | rollback [<id>] | login [--user=]`** — what is installed and behind; an update takes a snapshot of the database and the files first, checks that the site still answers, and goes back by itself when it does not; `login` is a link into wp-admin, good once, for a minute. Code kept in Git (Bedrock, Radicle, a custom app with a repository) is not updated here: a deploy would undo it.

#### Docker services (lib/docker.sh)

- **`cipi docker install | presets | add <name> --preset=<p> | --image=… --port=… | list | show | start|stop|restart | logs | pull | remove [--purge]`** — what runs beside the apps: Mailpit, Gotenberg, RabbitMQ, MongoDB, or any image. **Ports are published on 127.0.0.1 only** (Docker's firewall rules are read before ufw's); a memory, CPU and process limit and `no-new-privileges` on every service; never privileged, the host's network or Docker's socket. Its environment is in a file root alone reads. The apps stay as they are, under nginx. The panel adds presets and images of its own too: whatever the image, the compose file is Cipi's.
- **Compose projects of your own: `cipi docker add <name> --git=<repository> [--branch=] [--path=]` or `--compose=<file or folder>|-|staged`.** A stack of several containers — a web front, a worker, its database — from a Git repository (HTTPS, or SSH with a deploy key made for it: `cipi docker key <name>`) or from a compose file, built here when it has a `build:`. **Its compose file is read by Compose as the user `nobody`** — an `env_file` or an include that names a file of root's is not read at all — **and then checked against a list**: the keys a service may set are named (a key that is not on the list is refused, so one Compose adds later is refused until it is looked at); never `privileged`, `cap_add`, `devices`, the host's network, pid or ipc, `seccomp`/`apparmor` off, a privileged hook, a GPU; nothing mounted from outside the project's folder, no link out of it, no volume or network of another project or with driver options, no build context, Dockerfile or build network that reaches past it, no secret read from the server's files or root's environment. What is refused is said line by line, and nothing runs until the whole file is taken. To every container Cipi adds what it adds to a service: its ports moved to Cipi's on 127.0.0.1 (kept across updates), a memory and CPU limit where the project sets none, a process limit, `no-new-privileges`, capped logs; images it builds get Cipi's names. The file Cipi runs is written to `/opt/cipi/docker/<name>/compose.yml`, root's alone; values given with `--env=` feed its `${VARIABLES}` and stay out of Cipi's records and logs. **`cipi docker pull <name>`** reads the repository again, checks it again, pulls and builds — a file that is refused now, or a build that fails, leaves it running as before. `remove` keeps the project's folder and volumes, `--purge` deletes them and its deploy key. **`cipi docker stage <name>`** checks a compose file sent on standard input and keeps it for `add --compose=staged`: the panel's way, which never names a file of the server.
- **Private registries: `cipi docker login <registry> --username=…`** (the password or token on standard input, to `docker login --password-stdin`), `logout`, `registries`: private images for a service or a project, the credentials in root's Docker configuration, never on a command line, in a log or in Cipi's records.

#### Cipi Mailer (lib/mailer.sh, lib/cipi-mailer.py)

- **`cipi mailer check | install --hostname=<name> [--port=587] [--implicit=465] | port <n> | access open|<ip>… | domain add|show|limit|rotate|remove | user add|password|remove | relay <host> | test <from> <to> | queue | log | tls | on | off | uninstall`** — an SMTP service to send mail through, for any number of domains. Send-only: Postfix takes mail from whoever signs in — an app of this server or of another — signs it with the domain's DKIM key (OpenDKIM) and delivers it. No mailbox, nothing received, port 25 is not opened; without a user name, a password and TLS nothing is taken.
  - **The port clients sign in on is chosen** (587, 465, 2525, any; a second one with TLS from the first byte): a provider that blocks 25 or 587 for the app's server is passed with another. **To the recipients mail always leaves on their port 25**: where this server's provider blocks it, another port does nothing — `check` tries it first and says the two ways out, asking the provider or `relay` (another SMTP server, over TLS; its password read from standard input).
  - **A domain** has its DKIM key (2048 bits, rotated under a new selector with `rotate`), its users — `smtp@<domain>` is made with it, password shown once — and a limit of messages a day. **A user sends from addresses of its own domain and no other.** The limits are asked of Cipi by Postfix itself, for each recipient: a message over the limit is deferred with why.
  - **`check`**, for the server: port 25 out, the name it presents, its reverse DNS and that it comes back to the same name, its certificate, the blocklists (a list that refuses the resolver is not read as a listing). For each domain: SPF, DKIM, DMARC and MX — each with the record to publish and whether it is there.
  - `log`: who sent to whom and how it ended, totals by domain — never a subject or a body. `queue`, `test` (a message through the same signing and delivery), fail2ban on failed sign-ins, the port open to everyone or to given addresses.
  - The panel runs all of it but `uninstall`. `cipi smtp` is unchanged: where Cipi's own notifications go.

#### Cipi Storage (lib/storage.sh), and buckets in a backup profile

- **`cipi storage install | bucket create|show|quota|delete|list | key create|show|delete|list | allow|deny <bucket> <key> | link|unlink <bucket> <app> | lifecycle <bucket> | cors <bucket> | public <bucket> on|off | endpoint <domain>|off | export|import <bucket> <file> | uninstall`** — S3 object storage on the server, for its apps: Garage (Deuxfleurs, AGPL), one node, every listener on 127.0.0.1 — the S3 API on port 3900, reached by the apps without leaving the server. Nothing of it is reached from outside until asked.
  - **One bucket, several apps.** `cipi storage link <bucket> <app>` gives the app a key of its own on the bucket (`read`, `write` or `read-write`) and writes `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_DEFAULT_REGION`, `AWS_BUCKET`, `AWS_ENDPOINT` and `AWS_USE_PATH_STYLE_ENDPOINT` between two marker lines of its `.env`. A multi-tenant project — a shop, its back office, its workers — shares the storage, not the credentials: `unlink` takes one app's key back and the others are untouched. An app whose `.env` already names `AWS_*` of its own (a bucket on AWS, say) is not touched: the values are printed. An app that is deleted loses its key; the bucket stays.
  - **Access** is a key's scope on a bucket — `read`, `write`, `read-write`, `full` — set exactly (`allow` again with another scope takes away what is not in it), public or not, and CORS. A key for something that is not an app of this server: `key create`, its secret shown once, then `allow`.
  - **Quota** (a size, a number of objects) and **lifecycle**: objects — all, or those under a prefix — deleted a number of days after they were written, and uploads left unfinished cleaned (`--expire-days`, `--prefix`, `--abort-days`). **CORS**: the origins whose pages may upload straight from the browser.
  - **From outside, two separate things**, each with its own site in nginx and a Let's Encrypt certificate: `public <bucket> on --domain=media.example.com` lets anyone *read* one bucket, as a site (Garage's web listener, for that bucket alone — writing still takes a key); `endpoint s3.example.com` puts the S3 API on a domain, for other servers — a key is asked, as always. The admin API is never put anywhere. A domain that is an app's, or another site's, is refused.
  - **What Garage does not have, and Cipi does not pretend to**: IAM policies, ACLs on single objects, versions of an object, object lock. An object written over or expired is gone — which is what the backup line is for.
  - **`cipi backup profile add <name> --scope=storage --buckets=media,docs-*`** — a line of a backup profile for the buckets, as there is for the apps' files and the databases: each bucket named (patterns with `*`; none until named — a bucket can be many times the size of everything else) is archived with its settings beside its objects, encrypted and sent to the profile's destinations like the rest, and listed in the manifest. `--scope=all` with `--buckets=` adds them to a profile that already keeps files and databases. `cipi storage import <bucket> <file>` brings one back; an archive that is not an export, or whose names leave its folder, is not imported.
  - The panel runs all of it but `export`, `import`, `uninstall`, a key's secret after it was made, and the choice of the folder the data lives in (`install --data=`).

#### Logs to a syslog server (lib/logforward.sh)

- **`cipi logs forward syslog <host> [--port=] [--protocol=tcp|udp] [--tls] [--apps=] [--system=on|off] | status | test | off`** — rsyslog, RFC 5424, a queue on disk while the collector is away. The panel reads the status and sends a test line; where the logs go is root's.

#### The panel's PHP settings, the caches

- **`cipi ini list [--app=<app>] --json`** (lib/ini.sh) — the settings of the catalog as one object: `scope` (`server` or `app`), `app`, `php`, `versions` (every PHP installed: a server-wide value is written for each), `fpm`, and `settings`, each with `key`, `type`, `description`, `value`, `source` and `set`.
  - `source`: `app` (`cipi ini set --app`), `limit` (`cipi app limits`: memory_limit), `server` (`cipi ini set`), `cipi` (OPcache's sizes for the server's RAM), `default` (PHP's own) or `unset`.
  - `set`: whether the value is written at this scope — what `unset` would take back. An app's list has `server_value` too: what the app follows without a value of its own.
  - `fpm: false` for an app PHP-FPM does not serve — Octane, Node, Laravel Rust, Laravel Go: a value in its pool would not reach it.
- **`cipi ini keys --json`** — `settable` (`key`, `type`, `description`) and `denied` (`key`, `reason`): `open_basedir`, `disable_functions`, `auto_prepend_file`, `extension` and the others the command refuses, each with why.
- **`cipi ini set <key>=<value> [<key>=<value>…] [--app=<app>]`** — several settings in one command. **Every pair is checked before any is written**: a denied key, an unknown one, a value that is not one, a key given twice — and nothing changes. PHP-FPM restarts once for all of them; each is logged, one notification names them all. What an upload size needs raised with it (`post_max_size`, `memory_limit`) is raised after every pair is written: a companion given in the same command below the value it must hold is raised too, and said. `cipi ini set <key>=` with no value names `cipi ini unset`.
- **`cipi ini unset <key> [<key>…] [--app=<app>]`** — several keys, one restart.
- **The panel** (`www-data` sudoers): `cipi ini list`, `cipi ini list *`, `cipi ini keys --json`, `cipi ini set *`, `cipi ini unset *`. **Not `cipi ini reset`, not `cipi ini disable remove`**: those stay the server's shell. The catalog is the only thing that can be written, whoever asks.
- **`cipi cache <app> cookies [add|remove|set <name>…] [--json]`** (lib/cache.sh, #647) — the cookies of its own that keep a request out of the app's page cache. Cipi knows the cookies of a login and of a session; it cannot know every plugin's. A currency or a language switcher that works through a cookie (`wmc_current_currency`, `pll_language`) makes another page: without this, the page made for one visitor's currency was kept and given to the others. A visitor who sends one of the app's cookies reaches PHP, and what PHP answers is not kept; the others keep the cached page.
  - A name is letters, digits, `_` and `-`, 64 at most, with a `*` at its end for every name that starts so (`pll_*`); `*` alone — every cookie — is refused. 20 for an app. `remove --all` for none.
  - A map of the app's own (`$cipi_cache_own_cookie_<app>`, in its zone, next to the one of its paths): **it only adds reasons to skip**, Cipi's own rules always stay. With the cache on, the vhost is written again and nginx reloaded — `nginx -t` first, and everything back as it was when it refuses; with the cache off, the list is kept for when it is on.
  - In `cipi cache <app> --json` and in what the app's own user reads (`sudo /usr/local/bin/cipi-cache-clear <app> --status`): `cookies`, `cookies_max`. `cipi cache <app>` says them.
  - Not in this release: the same lists changed by the app's own user (the second part of #647).
- **`cipi cache <app> params [add|remove|set <name>…] [--json]`** (#647) — the app's own tracking parameters: query parameters that do not change the page (a campaign's, a newsletter's) and must not make a copy of it for each value. Maps of the app's own, beside Cipi's list; 20 for an app.
- **`cipi cache <app> warm on [--max=30] | off | now`** (cache-wp #26) — after a purge or a deploy the home page and the pages of the site's sitemap are asked for again, slowly, from this server; a page counts when the second request finds it in the cache.
- **The object cache for Bedrock and Radicle** (#645): `cipi cache <app> object on` makes the app's Valkey and writes `WP_REDIS_*` between two marker lines of the `.env` the project reads — never into a committed file. It says the four `Config::define` lines the repository needs once, and is `ready` when they are there. `--json`: `layout`, `config.target`, `config.project_file`, `config.wired`.
- **`cipi help`** and completion for every command above; the notification catalog: `secscan_issue`, `secscan_report`, `secscan_error`, `wp_update`, `wp_update_fail`, `wp_login_link`, `log_forward`, `docker_service`, `pitr_config`, `pitr_recover`, `pitr_fail` and the ones of Shield, the balancer, encryption and the SSH port.

### Changed

- **The panel API's whitelist** (`www-data` sudoers, lib/cipi-api-sudoers.sh) has the new commands, each as far as a panel should reach, written for sudo-rs (Ubuntu 25.10+) too: no wildcard in an argument but a bare final `*`. Not in it: `cipi encryption` beyond its status, `cipi waf uninstall`, `cipi ini reset`, `cipi ssh port <n> --now`, where the logs are forwarded, a compose file or folder of the server for a Docker project (the panel sends the file), `cipi db pitr off --purge`.
- **Deleting an app** also removes its analytics, its Security Scanner data and its WordPress snapshots, takes it out of log forwarding, and leaves its Docker services running without its name.
- **nginx stays.** Caddy was weighed against it for this release: its automatic TLS is what Cipi already does with certbot, and everything above — the page cache, Shield's maps, the WAF's verdict request, the Optimizer, the balancer's TCP — is written for nginx. Nothing to gain that would pay for moving every app.

### Fixed

- **The page cache: WordPress's back office in `/wp/` is never cached by rule** (#646, by Davide Prevosto in #649). The map of the paths that are never cached named `/wp-admin`, `/wp-login.php`, `/wp-cron.php`, `/xmlrpc.php` and `/wp-comments-post.php` at the root only. Bedrock and Radicle keep WordPress in `/wp/`: `/wp/wp-admin/`, `/wp/wp-login.php` and the others matched nothing. Nothing was found cached by mistake — WordPress's own headers and its login cookie kept those answers out — but it was those headers that did it, not the rule written for it. The rule takes them at the root and in `/wp/`; a page under `/wp/` is a page like any other; `/wp-json` is at the root in both. `cipi cache <app> exclude` says so. **Migration 6.0.0** writes the maps again where they are (an app had its page cache on) and only when they differ: `nginx -t` before anything is written and before the reload, the maps put back when it refuses.

### Not in this release

- Downloading a database dump from the panel (#642), and the limits on API tokens it waits for (gui #50).
- A database shared between the servers behind a balancer: each backend needs the same data, and Cipi does not replicate a database.
- Log forwarding to anything but syslog (Loki, Elasticsearch and the others read syslog, or take an agent of their own).
- In the Security Scanner: DNS and mail checks (SPF, DMARC), port scans, subdomains, compliance packs.
- Point-in-time recovery for PostgreSQL (WAL archiving), and for databases kept on RDS.
- In Cipi Storage: a file browser, transfers and mirrors between storages, users and roles, SSO — that is Johnny (johnny.web.ap.it), a storage server of its own; more than one node; and what Garage itself has not (IAM policies, object versions, object lock).

### Tests

- New: `verify-shield` (114), `verify-realip` (97), `verify-balancer` (176), `verify-ssh-port` (51), `verify-encryption` (71), `verify-traffic` (62), `verify-optimizer` (131), `verify-analytics` (69), `verify-secscan` (130), `verify-cache-params-warm` (39), `verify-slowlog` (31), `verify-logforward` (28), `verify-wp` (40), `verify-docker` (62: presets and images, projects from Git and from a file, the policy case by case, a file of root's read as nobody, updates that are refused or fail, registries), `verify-pitr` (36), `verify-mailer` (50), `verify-storage` (53), `verify-ini-panel` (45), `verify-cache-cookies` (52), `verify-object-cache-bedrock` (36), `verify-cache-wp-subdir` (7: the never-cached paths read as nginx reads them, on real request URIs — by Davide Prevosto, from #649).
- Run against the real thing where the test machine has it: nginx (the page cache's maps and zones, tracking parameters, warming, Shield's maps, the balancer's vhosts, the Optimizer's module), rsyslog (the configuration, and lines received by a listener), MariaDB (point-in-time recovery, end to end, in a server of the test's own), Postfix, OpenDKIM and Cyrus SASL (Cipi Mailer: sign-in over TLS, DKIM signing, the limits, delivery to Postfix's own smtp-sink), `docker compose config`, and Trivy, Gitleaks and Nuclei for the Security Scanner. With stand-ins: LUKS, sshd, the WAF's build, certbot, WP-CLI, WPScan, Nikto, Semgrep, ZAP, a Docker daemon, MySQL, and Garage (a stand-in for its admin API written to its published v2 contract, and one for the `aws` command: Cipi Storage has not met a real Garage in these tests).

---

## [5.34.0] — 2026-12-17

**The PHP security release of 17 December: 8.2.37, 8.3.38, 8.4.29, 8.5.14 and 8.6.1.** Announced the day before with *critical* as its highest severity, for issues that "require either non-default configuration or uncommon setups". The update installs them and restarts PHP-FPM; from this release on anything older is reported as vulnerable.

**The deploy key of an app has a command of its own: `cipi app deploy-key <app>` shows it, `--regenerate` replaces it** — with a token for the forge, without one, and now also with a token that may not manage that repository: as first written, the forge's refusal was the end of the command, and a key someone had added by hand could never be replaced.

**`cipi deploy <app> -vvv`**: Deployer's verbosity reaches Deployer. **`cipi db uninstall`** asks what is meant — MariaDB replaced with MySQL (or the other way), or no database server on the machine at all, for apps whose database is on Amazon RDS or anywhere else.

### Security

- **PHP security release of 17 December: 8.2.37, 8.3.38, 8.4.29, 8.5.14, 8.6.1.** `php_security_floor` is raised to them. Migration 5.34.0 runs `cipi php upgrade`, which installs them from the repository and restarts every PHP-FPM that changed; a repository that does not have them yet changes nothing, and the nightly run (03:30) installs them when it has. From this release on `cipi php list`, the nightly `cipi php upgrade` and `cipi pending` report the releases that were the floor until today (8.2.36, 8.3.37, 8.4.28, 8.5.13, 8.6.0) as vulnerable. What is fixed, read from the PHP project's changelogs — fifteen CVEs, the same in every branch — and where a Cipi server stands:
  - **CVE-2026-128988**, shell escaping (`escapeshellarg`, `escapeshellcmd`) bypassed with a legacy charset: command injection. By its title it needs a locale with such a charset (Big5, GBK, Shift_JIS) and input that reaches a shell. This one concerns Cipi's own code too: the panel API builds its `sudo cipi …` command lines with `escapeshellarg`. A server whose locale is UTF-8 or C — what Ubuntu gives it — is not the case the title describes; one set to a legacy locale is exposed until PHP is updated.
  - **CVE-2026-150185**, stale multibyte state in the same functions hangs requests **on ZTS builds**: FrankenPHP is one — the Octane apps.
  - **CVE-2026-151070**, MySQL string escaping bypassed with the `gb18030` charset: SQL injection where the connection uses that charset and queries are built by escaping (Laravel's default is `utf8mb4` and bound parameters). **CVE-2026-151083**, mysqlnd reading past a packet of the server's: it needs a database server that sends them.
  - **CVE-2026-150690** and **CVE-2026-150691**, OPcache: a type confusion in the shared cache that crashes workers, and JIT memory corruption after a process is killed while compiling — the JIT is on where `cipi app jit` turned it on.
  - **CVE-2024-8928**, temporary files of aborted requests left behind, until the disk is full.
  - **CVE-2026-150739**, an endless loop in `DateTimeZone::getTransitions()`; **CVE-2026-150728**, the session files handler telling whether a path exists (strict mode); **CVE-2026-151055** and **CVE-2026-151056**, WSDL schemas that crash PHP — `soap` is one of the extensions Cipi installs.
  - In parts a Cipi server does not run: **CVE-2026-151113** and **CVE-2026-150630** (the Apache module), **CVE-2026-150387** (PHP-FPM's sample status page, the HTML file shipped as an example: Cipi does not serve it, and the status path of the panel API's pool answers 127.0.0.1 only), **CVE-2026-151112** (PDO Firebird).
  - Not reached by apt: an Octane app runs the PHP inside its FrankenPHP binary. `cipi php upgrade` lists each one with its PHP and calls it vulnerable until the app has a FrankenPHP build on a fixed release. And PHP 8.1 and older get none of these fixes.
  - **Which of these is the critical one is not said here**: the changelogs name the fixes, not their severity, and the advisories were not read for this release. What is said above about each is read from its title.

### Added

- **`cipi app deploy-key <app> [--json] [--raw]`** (lib/deploy-key.sh) — the key the repository reads, alone on its line to copy; its fingerprint; the repository and its branch; on the forge, *added by Cipi ✓* with its ID, or where to add it (GitHub, GitLab, Bitbucket, Azure DevOps, Origin, CodeCommit — every forge for a git host Cipi has no API for: Gitea, Forgejo, a server of your own, with `--trust-host`) and the token that would let Cipi do it. `--raw` prints the key and nothing else, for a script; `--json` everything, for the panel. On AWS CodeCommit the key is the RSA one IAM has (`~/.ssh/id_rsa.pub`), not the ed25519 one.
- **`cipi app deploy-key <app> --regenerate [--manual] [--yes] [--json]`** — a new key in place of the old one.
  - **With a token for the forge** (`cipi git status`): the new pair is made beside the old one, as the app user, and put on the repository first. Then the pair takes the old one's place, `~/.ssh/authorized_keys` gets the new line instead of the old one (Deployer signs in to localhost with it; other lines are kept), the old key is taken off the repository — by the ID Cipi saved and under any other ID the forge has it — and the repository is read with the new key, branch included.
  - **With a token the forge refuses** — a fine-grained one that does not list the repository, an account that is not its admin: GitHub answers 404 — the reason is shown and, on a terminal, the question is asked: *Make the new key all the same?* Yes goes on as without a token; no, or no terminal, changes nothing — key, `authorized_keys`, apps.json — and the output names `--manual`. **`--manual` does not ask the forge at all**: the key is made here and added to the repository by hand. (As first written — the version of 16 December on `master`, never released — the refusal ended the command whatever the reason: with a token saved that could not manage the repository, a key could not be regenerated at all.)
  - **Without a token**, or on a git host Cipi has no API for: the key is made all the same, and the output says where to add it and which old key (its fingerprint) to remove. Deploys fail until it is there, so on a terminal it asks first (`--yes`: it does not). The ID Cipi had saved was the old key's and is dropped.
  - **A public repository that is not yours, or none**: a new key here, nothing to do on the repository.
  - Refused while a deploy of the app is running. CodeCommit: both keys are new, the RSA one on IAM and `~/.ssh/config` naming its new ID.
  - Logged (`DEPLOY KEY REGENERATED: shop provider=github registered=true old=SHA256:… new=SHA256:…`) and notified as `git_configure`. With `--json` the answer alone is on standard output (`regenerated`, `manual`, `forge_error`, `registered`, `previous_fingerprint`, `previous_removed`, `repository_access`); the steps go to standard error.
- **The same, with the app first: `cipi app <app> deploy-key [--regenerate]`.**
- **The panel** (`www-data` sudoers): `cipi app deploy-key *`. It asks before regenerating; the command asks only on a terminal.
- **`cipi help app`** (a *Deploy key* section), **completion**: `deploy-key`, `--regenerate --manual --yes --json --raw`.
- **`cipi deploy <app> -v | -vv | -vvv`** (`--verbose` = `-v`, `--verbose=1|2|3`; with `--rollback` too) — Deployer's own verbosity: its commands, their output, everything it knows (the ssh client's calls among it). **Until now an option with one dash was dropped without a word** — Cipi's parser reads `--name` alone — so `cipi deploy shop -vvv` ran as quiet as without it, on the day someone needed to see which command a deploy was waiting on (a port closed on the network, in the report that asked for this). What it prints is in the deploy log as well, as every line of a deploy is. **Nothing else of `dep deploy` is passed on** — `-f`, `-o` and the like would deploy something Cipi did not write — and any other option with one dash is now refused, not ignored. `cipi deploy -vvv` with a default app (`cipi use`) gets the app filled in.
- **`cipi db uninstall <mariadb|mysql|pgsql> [--switch | --remove] [--yes] [--force] [--no-dump] [--plan] [--json]`** (lib/db.sh) — until now it refused the default engine and any engine an app had been created on: on most servers, it refused. It asks what is meant — on a terminal, for the server on port 3306, a menu with the two and a way out:
  - **`--switch`**: MariaDB replaced with MySQL, or MySQL with MariaDB — `cipi db switch`, under its rule: a server with no databases on port 3306, the data is not converted.
  - **`--remove`**: no database server on this machine — for apps that read theirs elsewhere (Amazon RDS, a managed database, another server). The default engine too, and with apps on it. **What it keeps**: a dump of every database in `/var/backups/cipi-db-uninstall/<server>-<time>/`, root only (`--no-dump`: not made); the data directory, moved aside as `/var/lib/mysql.<server>-removed-<time>` and not deleted — the same server installed again reads it; the command-line client (`mariadb`, `mysqldump`; `psql`, `pg_dump`), which Laravel's `schema:dump`, `cipi aws database` and a dump of a database elsewhere need. **What it refuses**, before anything changes: an app whose `.env` still points at this server (`DB_HOST` 127.0.0.1, localhost, none — an app on RDS through `cipi aws database`, with another `DB_HOST`, or on SQLite is not in the way) without `--force`; a dump that fails; a server that does not answer, without `--no-dump`; a dump or a backup running; an apt plan that would take anything else with it. Never implicit without a terminal: `--yes`.
  - **The default engine** moves to the other one when it is installed. With none, the server has no database of its own: `cipi db engines` says so (`--json`: `"local": false`), and **`cipi app create` makes a Laravel app without a database here** — its `DB_*` lines are in `.env`, to point at yours — instead of *No database engine installed*. `--db=` for a custom, Node or WordPress app says so and names `--no-db`. `cipi db install <engine>` brings one back.
  - **`--plan [--json]`** changes nothing and says what would be found: the databases, the apps and where each reads its database, whether `--switch` is possible, the default engine afterwards. `--json` on the command itself: the answer alone on standard output (`action`: `removed` or `switched`, `dumps`, `data_kept`, `default`), the steps on standard error.
  - The name is the server's: `cipi db uninstall mysql` on a server that runs MariaDB is refused, with the right one.
  - Logged, and notified as **`db_uninstall`** (Database) — sent before, and never in the list of triggers.
- **The panel** (`www-data` sudoers): `cipi db uninstall *`. The panel asks first and passes `--yes`.
- **`cipi help deploy`**, **`cipi help db`**, completion: `-v -vv -vvv --verbose=`; `--switch --remove --yes --force --no-dump --plan --json`.

### Changed

- **`cipi deploy <app> --key`** shows what `cipi app deploy-key <app>` shows (and takes `--json`, `--raw`): one place for the key, the forge and where it goes.
- **The hints that named `cipi deploy <app> --key`** — a deploy refused with *Permission denied (publickey)*, a repository the key cannot read on a git host Cipi has no API for, a preview whose key cannot read its repository yet — name `cipi app deploy-key <app>`.
- `cipi git refresh --rotate-keys` swaps the line in `authorized_keys` with the same function as `--regenerate` (`_git_authorized_keys_swap`, lib/git.sh); nothing else changes for it.

### Fixed

- **A database server removed on purpose is not a service that is down.** `cipi service list`, and the monitor that reads the same list every five minutes, named `mariadb` on every server: after an uninstall — possible until now only where PostgreSQL was the default — the monitor reported *mariadb is not running*, critical, for good. The server on port 3306 is left out of the list when it is recorded as not installed and its unit is gone.
- **A GitHub, GitLab or Bitbucket 404 for a deploy key or a webhook says which of the two it is.** *'acme/shop' is not visible to the saved token* sent people to check a repository name that was right: the forges answer 404 to a token that reads the repository and may not manage it. The repository is asked for first; when the token reads it, the message says so and names the permission (`Administration: Read and write` on GitHub).

### Notes

- **Migration 5.34.0**: `cipi php upgrade`, now. A failure of it is a warning and the migration completes — one that aborts makes `cipi self-update` refuse the whole release. Nothing else here needs one: the panel's sudoers are written again by every update.
- **`cipi db uninstall` without a terminal used to run with no flag at all** (where it was not refused). It now needs `--yes`: a script that called it has to say so.
- **Where the deploy key report came from**: a server with a GitHub token saved and an app whose repository that token may not manage. `cipi app deploy-key <app> --regenerate` answered *GitHub did not take the new key … Nothing changed* every time. On that server now: the same command asks whether to make the key all the same, or `--regenerate --manual` makes it at once; the key is then added under the repository's *Deploy keys* and the old one removed.
- **The suite.** New: `tests/verify-php-security-2026-12-17.sh` (13 checks: the floors, the state of each release before and after, the migration with an upgrade that fails), `tests/verify-deploy-verbose.sh` (20: the options, the command line Deployer is run with, what is refused), `tests/verify-db-uninstall.sh` (51: the plan, every refusal, the removal in order — dumps, stop, apt — with apt, dpkg, systemctl and the database clients as stubs that keep state, the menu on a real pseudo-terminal). `tests/verify-deploy-key.sh` has 59 (10 new: the refusal on a terminal answered no and yes, `--manual`, the two 404s). The whole of `tests/` was run on this release and on the one before it, script by script: three differ, each on checks that pin the floors of their day — 5.9.1 (five more: the floors, 8.6.0 as patched), 5.10.0 (two: a FrankenPHP build on PHP 8.5.11 was patched then) and 5.17.0 (one: a build on PHP 8.6.0). Every other script ends as it did, the ones that already failed included.
- **The panel and the clients follow.** cipi/api 1.62.0: `GET /api/apps/{name}/deploy-key`, `POST /api/apps/{name}/deploy-key/regenerate` (`manual`), `verbose` 0–3 on a deploy and a rollback, `local` on `GET /api/dbs/engines`, `GET` (the plan) and `POST` (`action` `switch` or `remove`, `force`, `no_dump`) on `/api/dbs/engines/{engine}/uninstall`, and the MCP tools for each. cipi/gui 4.27.0: the deploy key on an app's Deploy page, the verbosity of a deploy, *Uninstall…* under Server → Databases. The PHP SDK and cipi-cli have the same calls and commands (`cipi-cli apps deploy-key`, `deploy -vvv`, `db uninstall`). Each answers plainly on a server whose Cipi is older than 5.34.0. None of them was run against a real server either: the API against a stand-in for `cipi`, the panel against its demo API.
- **Not run on a real server.** No real apt removed a real MariaDB, MySQL or PostgreSQL here: that `mariadb-server` and its plugins go while `mariadb-client` stays is what the packages' dependencies say and what the simulated purge checks on the server itself before anything is touched — the removal of PostgreSQL's packages by name (everything `postgresql*` that is not `postgresql-client*`) even less so. No real Deployer was run with `-vvv`, no real GitHub refused a key, and no repository was asked for the PHP packages: which of packages.sury.org, the Launchpad PPA and the Ubuntu archive has them today is not known here.

---

## [5.33.0] — 2026-12-15

**Cipi on a private network.** A server the internet cannot reach — in a VPC, on premises, behind a VPN — gets no certificate from Let's Encrypt over HTTP, and its apps, panels and Git server often have certificates of a CA of the company's own. Two commands make Cipi at home there: `cipi ssl trust` puts that CA in the server's store, so the health checks, PHP, Git, Composer and certbot trust what it signs, and `cipi ssl acme` asks every certificate of its ACME server — step-ca, Vault PKI, EJBCA — instead of Let's Encrypt, issued and renewed the same way. With the installer's `SERVER_IP`, `SSH_HARDENING=low` and the panels' `--cert= --key=` at setup, the whole of it is the new guide *Cipi on a private network*.

**The page cache keeps the keys of a large cache, and knows a session when it sees one** (#637, #639, from the community): the room for the keys grows with the size of the cache, `<app>-session` (Laravel 11+, Acorn) is a session and WooCommerce's `sbjs_session` is not.

**logrotate.service no longer fails every night** (#640). **Durations read as people read them** — `Duration: 9m 14s`, not `554s`. **python-cloudflare's thirty-line warning** is gone from a DNS-01 certificate's output.

### Added

- **`cipi ssl trust`** (lib/ssl-ca.sh) — `[list] [--json]`, `add <file> [--name=NAME]`, `add --pem-stdin` (the panel), `remove <NAME>`.
  - **The CA goes into the system's store**, `/usr/local/share/ca-certificates/cipi/<name>.crt` and `update-ca-certificates`: curl and the post-deploy health check, PHP (OpenSSL, cURL), Git, Composer and certbot trust what it signs. Without it, an app served with a certificate of the company's CA failed every health check — and a release with automatic rollback went back — and the panel could not reach the API of a server that has one.
  - **Checked before it is added**: one certificate per name (a bundle is refused, with the reason), not expired, a CA's (`CA:TRUE`) or self-signed — a server's certificate is refused: trust the CA that issued it. The same certificate already trusted, under any name, is not added twice. The name comes from its CN when none is given.
  - **If `update-ca-certificates` fails**, the file is taken back out and nothing is added.
  - Logged, and notified as **`ssl_trust`** (Security). The output says that Node keeps its own list (`NODE_EXTRA_CA_CERTS`).
- **`cipi ssl acme`** — `[show] [--json]`, `set --server=<directory URL> [--eab-kid=ID --eab-hmac=KEY] [--ca=<file>]`, `remove`.
  - **Every certificate Cipi asks certbot for goes to that server**: apps over HTTP-01 and over Cloudflare DNS-01, previews, `cipi api`/`cipi gui` and their `ssl` and `move`, the server's domain for webhooks (`certbot_ca_args`, lib/common.sh). certbot writes the server in each certificate's renewal file, so **each certificate renews where it was issued**: changing the CA leaves the existing ones as they are until they are asked for again — `show` and `remove` say which ones renew from it.
  - **Asked first**: the server must answer with an ACME directory (`newAccount`, `newOrder`) over HTTPS trusted here; otherwise nothing is saved, and a TLS error names `cipi ssl trust add` (or `--ca=`, which trusts the root in the same step).
  - **The external account binding** is kept in the vault (`ssl-acme.json`), given to certbot only while it has no account on that server — after that the HMAC key stays off the command line — and never shown: `--json` says `eab` and the key id.
  - The messages name the CA (*Requesting a certificate from the ACME CA at ca.internal:9000*); `cipi ssl status` says where new certificates come from and how many CAs of your own are trusted. Logged, and notified as **`ssl_acme`** (SSL).
- **The panel** (`www-data` sudoers): `cipi ssl trust *`, `cipi ssl acme *` — the CA on standard input only, never a path of the server.
- **`cipi help ssl`**, completion: `trust`, `acme`. **`cipi help api`/`gui`** and their usage lines say that `cipi api <domain>` and `cipi gui <domain>` take `--cert= --key= [--chain=] | --pem-stdin` at setup — there since 5.25.0, shown nowhere.
- **`fmt_duration`** (lib/common.sh): 45s, 9m 14s, 1h 5m — a zero part left out (2m, 1h).

### Changed

- **The page cache: room for the keys of a larger cache** (#637). The zone of an app's page cache holds the keys of its pages, and was 10 MB whatever the size: about 80,000 pages. An app given 2g or more filled its keys before its disk, and nginx deleted pages long before `max_size`, without a word. The zone is now 1 MB for every 100 MB of cache, 10 MB at least — the same as before up to 1g, byte for byte; 2g → 20m, 100g → 1024m.
- **The page cache: which cookies are a session** (#639). `<app>-session` is — the Laravel skeleton names the cookie with a hyphen since Laravel 11, and so does Acorn (Sage, Radicle): a visitor with it could be served another visitor's page (a CSRF token, a Livewire form). WooCommerce's `sbjs_session` is not — the order attribution sets it for every visitor, so from the second page on nobody got a cached page.
- **Durations in every message**: the deploy notifications (`Duration: 9m 14s`, by `cipi deploy` and by a webhook's deploy — `cipi-app-deploy` carries its own copy of the function, kept the same by a test), *Deploy completed (release 63, 1m 35s)*, `cipi.log` (`DEPLOY OK: shop release=63 in 1m 35s`), `cipi deploy --status`, `--releases` and `--history`. **The deploy log's banner keeps its seconds** (`duration=554s`): the panel and `cipi deploy --status` read them back.
- **The messages of a certificate that failed** name the CA it was asked of, and for the panels the way to a certificate of your own.

### Fixed

- **logrotate.service failed every night** (#640). Cipi's rule for the security logs (`cipi-security-logs`) names `/var/log/auth.log` and `/var/log/ufw.log`, and so do Ubuntu's rules for rsyslog and ufw: logrotate refuses a log named twice — "duplicate log entry" — and ends with exit 1.
  - **`logrotate_distro_dedupe`** (lib/common.sh): the name is taken out of the other rule, with a comment where it was — rsyslog's keeps its other logs and its `postrotate` — and a rule left with no log at all is set aside as `<name>.disabled`, a name logrotate does not read: ufw's. Not with `dpkg-divert` (Debian's policy says not to divert a conffile); a conffile that is not there is one the admin removed, and dpkg does not put it back on an upgrade — what setup.sh already relies on for nginx's and fail2ban's rules. Only an exact path in a rule that is not Cipi's is changed; a glob, two other packages' rules, a `.disabled` already in the way are left as they are and said. A failed `logrotate.service` is reset.
  - **Run by** the installer, migration 5.33.0, and `cipi app fix-permissions` — what `cipi pending` names when an upgrade of rsyslog or ufw brings the name back.
  - **`logrotate_cipi_check`** (`cipi pending`, `cipi app fix-permissions`, the migrations) reads the whole configuration for a duplicate, not Cipi's rules alone: read on their own they cannot show it, which is why it went unreported.
  - **What it changed in fact**: the unit's state. With Ubuntu's logrotate (3.21) the other logs of rsyslog's rule — `syslog`, `kern.log`, `mail.log` — were still rotated: logrotate drops the name it refuses, not the whole rule (checked with the real logrotate).
- **python-cloudflare 2.20's warning** in the output of a DNS-01 certificate (reported by a user on Ubuntu 26.04): `python3-cloudflare` 2.20 — 26.04's; 24.04 has 2.11 — is the last 2.x release, published to print a thirty-line `PendingDeprecationWarning` every time it is used, and certbot's Cloudflare plugin uses it. Nothing was wrong: the certificate is issued. The library forces the warning (`warnings.simplefilter('always')`), so `PYTHONWARNINGS` cannot silence it; `certbot_output_filter` (lib/common.sh) leaves out its header, its `!! … !!` block and the source line after it — every other line passes, as it comes (`PYTHONUNBUFFERED`), and certbot's exit code with it — for DNS-01 issuance and `cipi ssl renew`.
- **The README's link to previews** (#638).

### Notes

- **Migration 5.33.0**, in three independent parts, each tolerating failure: the keys zone of a page cache larger than 1g (#637), the cookie map (#639), the logrotate duplicates (#640). The two contributions came with migrations numbered 5.33.0 and 5.33.1 as placeholders: they are one, so that a release of 5.33.0 does not run a 5.33.1 again at the next update.
- **Not carried by `cipi sync`**: the trusted CAs and the ACME server are the network's, set again on the server it moves to.
- **The API, the panel, the SDK and the CLI client follow** — cipi/api 1.61.0 (`/api/ssl/trust`, `/api/ssl/acme`, MCP `SslCaShow`), cipi/gui 4.26.0 (Server → Certificates; durations), the PHP SDK (`ssl()->trust()`, `trustFromFile()`, `trusted()`, `untrust()`, `setAcme()`, `acme()`, `removeAcme()`) and `cipi-cli` (`ssl trust`, `ssl acme`; durations). The documentation has the guide *Cipi on a private network* and the sections of `ssl`, `installation`, the panels and the page cache.
- **The suite**, run whole on this branch and on `master`: no failure that `master` does not have (those are the version checks of earlier releases and a few that need a real server). The harnesses of `verify-5.7.0.sh` and `verify-5.8.2.sh` define the new helpers of common.sh, `verify-5.25.0-ssl.sh` reads the longer completion of `cipi ssl`, and `verify-5.17.0.sh` the help topics as they are now (an assertion that was out of date before this release).
- **Not run on a real server.** `tests/verify-ssl-ca.sh` (47 checks) with a test PKI made by a real `openssl` — a root, a server certificate it signed, an expired CA — and `update-ca-certificates`, `curl` and certbot's ACME server stubbed; `tests/verify-logrotate-duplicates.sh` (30) with the real logrotate on Ubuntu 24.04's rules; `tests/verify-durations.sh` (10); `verify-cache-keys-zone.sh` and `verify-cache-acorn-session.sh` (23 and 23) on the merged migration. Not run: a real step-ca, certbot against it, `update-ca-certificates` on a real store.

---

## [5.32.2] — 2026-12-12

**From the panel, saving an S3 destination or the SMTP settings ended with "Stopped unexpectedly".** On a server where neither tool was installed yet:

```
Stopped unexpectedly at backup.sh:200 in _ensure_awscli() (exit 1): "${tmp}/aws/install" --update -i /usr/local/aws-cli -b /usr/local/bin &> /dev/null
Stopped unexpectedly at smtp.sh:26 in _smtp_ensure_msmtp() (exit 100): apt-get install -y -qq msmtp msmtp-mta
```

Neither line is recent — the first is from March, the second from July — and the same commands worked from a shell. What changed is where the panel runs them. It runs `sudo cipi …` from php-fpm, and since May 2026 the PHP packages a Cipi server has (deb.sury.org, `ppa:ondrej/php`) ship that unit hardened: `ProtectSystem=full` gives php-fpm a mount namespace of its own in which `/usr`, `/boot`, `/efi` and `/etc` are read-only — for everything it starts, root through sudo included. Cipi already remounted `/etc` there before writing its own files (5.8.5, 5.22.1), and took it for a php-fpm someone had hardened by hand: it is the package's default. Nothing did for `/usr`, so nothing could be installed from the panel: `dpkg` and AWS's installer both stop at their first file.

### Fixed

- **`cipi` started by the panel opens `/usr`, `/boot`, `/efi` and `/etc` again before it does anything else** (`_cipi_sandbox_open`, lib/vault.sh). Only when it is root, came through sudo, and is in a mount namespace that is not init's — a shell, cron, the nightly update and Cipi's own sandboxed units are none of that. Only those four trees, where root alone writes: PHP's workers could not write there before the sandbox and cannot after. And only what is read-only *for that namespace alone*: a mount that is read-only for init too (a folder the admin mounted so) and a filesystem that is read-only itself (a disk after an error) are left as they are. It lasts until that php-fpm restarts, and is written in `cipi.log` (`SANDBOX: /etc /usr opened for writing in the mount namespace of php8.5-fpm.service (through sudo, by www-data)`).
  - So from the panel: the SMTP settings (msmtp), an S3 destination and `cipi aws` (the AWS CLI), `cipi ssl dns set` (certbot's plugin), and whatever else installs a package or writes under `/usr` among what the panel may run — `cipi php install`, `cipi package install`, `cipi crowdsec enable`, `cipi zt tailscale`.
  - **This undoes `ProtectSystem=` for the php-fpm unit the panel runs under**, as soon as the panel runs a command — as the remount of `/etc` already did at the first change made from it. systemd.exec(5) says of these settings that privileged processes can undo them; root through sudo is one. A server that wants php-fpm's sandbox kept whole cannot have a panel run `sudo cipi` from it: see the note below.
- **What a command installs before it can go on is checked**, and says what stopped it in the words of the tool that stopped — a mirror that does not answer, a package apt cannot find, a full disk — instead of `Stopped unexpectedly at <file>:<line>` and "please report it":
  - **msmtp** (`cipi smtp configure`, `cipi smtp test`): `Could not install msmtp msmtp-mta (apt-get install, exit 100):` and apt's errors. `configure` stops before it saves.
  - **The AWS CLI**: one installer (`awscli_ensure`, lib/common.sh) for the backups and for `cipi aws`, which each had a copy. Its two folders are checked before 80 MB are downloaded; the download, the archive and AWS's installer each say why they stopped — the installer's output went to `/dev/null`. What it prints goes to standard error: `cipi backup destination add --json` had `→ Installing AWS CLI v2…` before its JSON the first time. It unpacks in `/var/tmp` (300 MB, in a `/tmp` that is RAM on recent Ubuntu), and makes the links of an install an earlier run left without them.
  - **certbot's Cloudflare plugin** (`cipi ssl dns set`), **PHP** (`cipi php install`: a repository that does not answer `apt-get update` is a warning, packages that do not install an error of its own), the PHP repository's setup, PostgreSQL's package lists.
- **IP forwarding for a Lambda NAT** (`cipi serverless`, the host as NAT): the same sandbox keeps the kernel's settings read-only (`ProtectKernelTunables=`), `sysctl` failed there without a word and the functions had no way out until the next boot. `/proc/sys` is opened for that write, and a warning says so when forwarding is still off.
- **A stop nothing checks, in a sandbox that could not be opened** (a unit without `CAP_SYS_ADMIN`, a command that did not come through sudo), says so before it asks for a report: `cipi was started by <unit> in a sandbox where it cannot write /etc /usr (ProtectSystem=): if it was writing there, that is why — run the same command from a shell on the server.`
- **An AWS CLI first installed from a backup run was root's alone.** Since 5.30.0 a run stages its files under `umask 077` (GHSA-5g73-w7j4-xj75), and `cipi backup run` or `cipi backup fetch` on a server that had lost its CLI installed it from there: `/usr/local/aws-cli` `0700`, `aws` not runnable by anybody else — an app's deploy script, for one. The installer sets its own umask. The CLI installed when a destination is added — the usual way — never was.

### Notes

- **Checked for regressions of the last releases, as asked**: the two lines that stopped are old, and between 5.28.1 and 5.32.1 nothing changed around them — the two functions (the AWS installer gained the machine's architecture in 5.30.0, nothing else), the environment `cipi` sets up, what sudo gives the panel (rules were added to its sudoers; it has no `Defaults`). The fix of the advisory changes the umask and the staging folder of a run, which neither command goes through — and left the one side effect above. #605 (a prompt with nobody to answer) is the same family of message, not the same cause: nothing here waits for a terminal.
- **Both reports reproduced with 5.32.1, to the character**, by running it as the panel does — root, sudo's environment — in a mount namespace where `/usr` and `/etc` are read-only bind mounts (what `ProtectSystem=full` makes), with the real `apt-get` and AWS's real installer. The same two commands on this version, in the same namespace: msmtp is installed and the settings saved; the AWS CLI is installed and the command goes on to the bucket. **Not run under systemd's own sandbox, nor on a server**: there was no systemd where this was written. `systemctl show php8.5-fpm -p ProtectSystem` says whether a server has it (`full`).
- **`tests/verify-panel-sandbox.sh`** (53 checks): which mounts are the sandbox's, from mount tables; the two installers and what they say, with stand-ins for apt-get, curl and AWS's installer; and, as root, real mount namespaces on folders of the test — the server, the sandbox inside it, a folder the admin mounted read-only under `/usr` — with `cipi` started through sudo and not. On 5.32.1 it cannot build its sandbox: there is no shared installer to point at a folder.
- **The other way to do it, not done**: leave php-fpm's sandbox closed and have the panel's command start over outside it (`systemd-run --wait --pipe`). It would also lift what a remount does not (`PrivateDevices=`, `RestrictNamespaces=`: nothing Cipi does from the panel needs a device or a namespace today), at the price of a transient unit and two lines in the journal for every request of the panel, and of a command that outlives the request that started it. It could not be tried where this was written.
- No change to the panel or its API: the server needs this release (`sudo cipi self-update`, or the nightly update). Until then, installing the two tools once from a shell is enough for the two reports: `apt-get install -y msmtp msmtp-mta`, and AWS's three lines for the CLI.

## [5.32.1] — 2026-12-11

**A command that had done its work, or had not started it, said "Stopped unexpectedly"** ([#630](https://github.com/cipi-sh/cipi/issues/630), [#631](https://github.com/cipi-sh/cipi/issues/631)): `cipi monitor set disk` with thresholds in the right order, and `cipi php entry <app> <file>` on a custom app served from `htdocs` itself. Both reported by [donniewr](https://github.com/donniewr), each with its cause and its fix, and with the remark that they are one fault. They are, and it was in more places: **the server-wide `cipi ini list`, `get`, `set`, `unset` and `reset` stopped on every server without PHP 8.6**, and so did `cipi service status php` and `restart php`, `cipi node upgrade` without `--restart`, and `cipi app edit <app> --branch=…` for a Laravel app whose webhook is cipi/agent's. Nothing to migrate, nothing to change on a server.

**A deploy whose release is live is no longer reported as failed because an old release could not be removed**, and Cipi names what keeps it from being removed: a Supervisor program that is not its own, running the app as root. From the report of a server where every deploy ended in `rm: cannot remove '/home/<app>/releases/74/storage/logs/laravel-….log': Permission denied`.

**An app's PHP-FPM pool, its vhost and the database follow the server they are on** ([#634](https://github.com/cipi-sh/cipi/issues/634), suggested by [donniewr](https://github.com/donniewr)): `pm.max_children` up to what the RAM allows instead of 50 everywhere, idle children that scale with the pool, a request timeout of the app's own (`cipi app limits <app> --request-timeout=`), a database sized for more than 16 GB — and `client_max_body_size` in an app's own nginx directives, which was refused.

### Fixed

`[[ test ]] && command` is false when the test is, and that is the status of whatever it is the last command of. In three places that ends cipi, which runs under `set -e`: a function that was only called, a `$(…)` assigned on a line of its own (an assignment takes the status of its last command substitution), and a sourced file. Each of these was one of the three, and is now an `if` or a `[[ not ]] || command`.

- **`cipi monitor set disk --warn=85 --crit=95`** ([#630](https://github.com/cipi-sh/cipi/issues/630)) saved both values and then stopped:

  ```
  ✓ disk: warn = 85
  ✓ disk: crit = 95
  [ERROR] Stopped unexpectedly at monitor.sh:875 in monitor_command() (exit 1): (( w >= c ))
  ```

  `(( w >= c )) && warn "warn (…) is not below crit (…)"` was the last command of the function: with valid values the test is false. Only the wrong order — warn at or above crit — ended with exit 0. The values were saved either way; a script, or the panel, saw a failure. One value alone (`--warn=70`) stopped the same way.
- **`cipi php entry <app> <file>`** ([#631](https://github.com/cipi-sh/cipi/issues/631)) stopped before it changed anything on a custom app with no docroot — the one `cipi app create --custom` proposes, `htdocs` itself:

  ```
  [ERROR] Stopped unexpectedly at php.sh:153 in _php_entry() (exit 1): root="/home/${app}/htdocs$(d=$(app_get "$app" docroot); [[ -n "$d" && "$d" != "/" ]] && echo "/${d#/}")"
  ```

  The folder to look for the named files in was put together by a `$(…)` that ended in that test. The entry list was not saved and the vhost not written; a custom app with `--docroot=public`, and every Laravel app, were not affected. The list is set, and the warning about a file that is not there names `htdocs`.
- **The server-wide `cipi ini list`, `get`, `set`, `unset` and `reset`** (no `--app`) stopped on a server without PHP 8.6 — every server installed before 5.9.1 that did not add it:

  ```
  [ERROR] Stopped unexpectedly at ini.sh:278 in _ini_list() (exit 1): ver=$(_ini_installed_versions | tail -1)
  ```

  The list of installed versions is a loop of `[[ -d /etc/php/<version> ]] && echo`, and returned what its last test said: 8.6 since 5.9.1. `list`, `get` and `set` stopped before doing anything; `unset`, `reset` and `set --php=<version>` wrote the files and stopped before PHP-FPM was reloaded, so the values took effect at its next restart. With `--app` they all worked.
- **`cipi service status php` and `cipi service restart php`** stopped on the same servers, for the same loop over the PHP-FPM units; nothing was restarted. `cipi service status` and `restart` without a name were not affected.
- **`cipi node upgrade` without `--restart`** upgraded Node and then stopped: its last command was `[[ --restart ]] && prune the old patch releases`.
- **`cipi app edit <app> --branch=<name>`** changed the branch of a Laravel app — `apps.json`, `deploy.php`, `.env` — and stopped before "Branch → …" and before what comes after it on the same command (`--env`, `--repository`). It ended in `[[ -f ~/.cipi/webhook.json ]] && write it again`, a file only the apps whose webhook is Cipi's own receiver have. A deploy that takes the repository's default branch, for an app created without `--branch` on a repository with no `main`, stopped at the same point.
- **`cipi app create --custom` with a repository** stopped half-way when the Git host refused the deploy key (a token saved with `cipi git github-token` and the like, and a key the host does not take): after the warning that says so, `git_setup_repo` returned the status of `[[ a key was added ]] && success …`. The app's user, home and key were made; its PHP-FPM pool, its vhost and its entry in `apps.json` were not.
- **`cipi yml plan` and `cipi yml apply`** stopped on `aws: storage:` with no public folder, and on `aws: cache:` without sessions or with sessions already there: the line of the plan ended in a `$(…)` that adds a note in the other case.
- **`cipi zt tcp add <name>`** with a name that is neither a service nor a port stopped before its own answer, `Unknown service '<name>': mysql, mariadb, pgsql, redis, valkey or a port number`.
- Smaller ones, with no report behind them: `cipi ssh list` and `remove` with a session key `ssh-keygen` cannot read; `_crowdsec_nginx_files`, read in a pipeline, could make "does nginx set the real IP" answer no under `pipefail` when the last path it lists is not a file; the plan of `node:` in cipi.yml; and the last line of `common.sh` and `aws.sh`, `[[ -f <optional file> ]] && source it`, which made the whole file fail to load without that file.

### Added — sized to the server (#634)

The same numbers were written on a 2 GB VPS and on a dedicated server with 64 GB, and none of them could be changed to last: Cipi writes an app's pool and its vhost again at every change.

- **`pm.max_children` up to what the server's RAM gives a pool**, instead of 50 on every server — about 3 GB of a server with 64. The cap is the RAM left by a reserve for the system, the database and Valkey (a quarter of it, 1 GB at least), at 64 MB a child, and never under 50:

  | RAM | up to 4 GB | 8 GB | 16 GB | 32 GB | 64 GB |
  |---|---|---|---|---|---|
  | `--fpm-max-children` | 50 | 96 | 192 | 384 | 768 |

  A server sold with 16 GB reports a little less than 16384 MB to `free`, and gets a few fewer (186 with 15900 MB): `cipi app limits <app>` says the cap of the server it runs on. Over it, the cap is set and said, as 50 was — or the number asked for with **`--force`**, from the server's shell (the panel stays within the cap); the app keeps it every time its pool is written again. When the pools of a server add up to more children than its RAM has room for, the command says so and refuses nothing. In `cipi.yml`, `app.limits.fpm_max_children` is valid up to the same cap.
- **The idle children of a pool follow its size.** `pm.max_spare_servers` was 3 at most: a pool of 200 killed its idle children down to 3 after every burst and started them again at the next. From 32 children an eighth of the pool may stay idle, a third of that is kept ready, and the pool starts half-way between the two (50 → start 4, spares 2–6; 200 → 16, 8–25). **A pool of 31 children or fewer is written exactly as before.** One of 32 or more changes the next time it is written — a limit, a PHP setting, the PHP version, an update that writes the pools — and keeps a few more children idle: about 64 MB each.
- **`cipi app limits <app> --request-timeout=<seconds>`** (10 to 86400; `default` puts 300 back; `--fpm-timeout` is taken as the same option): how long a request of the app may take. It was 300 seconds in two places no command reached — `request_terminate_timeout` in the pool, and `fastcgi_read_timeout` inside the PHP location of the vhost, where `cipi nginx edit` cannot override it. The option sets both; for an Octane app, `proxy_read_timeout` and the two of the server block and the pool that answer for it while Octane restarts. nginx is tested before it reloads, and everything is as it was if it refuses. In `cipi.yml`: `app.limits.request_timeout`. PHP has a clock of its own, `max_execution_time` (300 in Cipi's php.ini): the command says so when the app is given more than it, and `cipi ini set max_execution_time=…` says the reverse, each with the other's command.
- **A new server's database follows its RAM further.** `innodb_buffer_pool_size` stopped at 4G, and `max_connections` was 100 on every server, which a large PHP-FPM pool exhausts ("Too many connections"). The buffer pool goes on to 8G for a server sold with 32 GB, 16G with 64 and 32G with 128; `max_connections` is 200 with 8 GB, 300 with 16, 500 with 32 and 1000 from 64. For a server installed from now on, and for the server `cipi db switch` installs. **A server that is installed keeps its `99-cipi.cnf`**: it is the admin's to edit, no update writes it — the two lines to change there are `innodb_buffer_pool_size` and `max_connections`, then `systemctl restart mariadb` (or `mysql`).

### Fixed — `client_max_body_size` in an app's own nginx directives (#634)

- **`cipi nginx edit <app>` refused the line its own template proposes**, `client_max_body_size 512M;` — and so did the panel's directives editor: every vhost has `client_max_body_size 256M;` in its server block, the app's directives are included in the same block, and nginx takes the directive there once (`"client_max_body_size" directive is duplicate`). An app could not take an upload over 256 MB. The vhost now leaves its own line out when the app's directives set it for the server block; one set inside a `location` of the app's own is no duplicate, and the 256M stays for the rest of the site. The directives are read for it as nginx reads them — a `}` or a `;` in quotes, a comment, a directive on two lines. An Octane app's fallback server takes as much as its vhost.
- **`cipi ini set upload_max_filesize=… --app=<app>`** over what nginx takes for that app says how to raise it there (`cipi nginx edit <app>`), and says nothing once the app's directives take as much.

### Fixed — a release live, a cleanup refused

What was on that server: Horizon set up by hand before Cipi ran it — the example of Horizon's documentation in `/etc/supervisor/conf.d/horizon.conf`, without its `user=` line, so as root. No version of Cipi wrote that file: an app's programs are in `/etc/supervisor/conf.d/<app>.conf`, each named `<app>-…` and run as the app's user. No deploy restarted it, so it kept running the release it had been started on, and wrote there as root: compiled views in `shared/storage`, and — once that release was removed — its folder again, with the next line of its log. The app's user cannot delete root's files, so Deployer's cleanup of old releases, the step after the switch, failed at every deploy; `rm -rf` by hand, and the folder was back before the next one.

- **Such a deploy was reported as failed.** "Deploy failed (exit 1)", and by mail "Nothing was published — the previous release is still serving", of a release that was serving, with the workers restarted on it. What follows a deploy did not run — `cipi.yml`, the post-deploy steps, the healthcheck and its automatic rollback, Lambda — and a push stopped deploying that commit ("automatic deploys paused"). A run whose release is live and whose one failure is `deploy:cleanup` is now a deploy that went through, with a warning: `cipi deploy` exits 0, a push is not paused, the log says `old releases not removed (74)` and `deploy OK`, and the notification is the one of a deploy that succeeded, with a line `Old releases: NOT removed (74)`. From a shell, the panel, the API or a push.
- **Nothing said why.** `cipi deploy` now does, under "Deploy completed":

  ```
  [WARN] The release is live, but Deployer could not remove the old release 74: files in it are root's, not shop's.
    Something that does not run as 'shop' writes in the app. Until it stops they come back, and every deploy ends this way.
    Supervisor runs 'horizon' as root from /etc/supervisor/conf.d/horizon.conf, which is not one of Cipi's:
        php /home/shop/current/artisan horizon
    No deploy restarts it: it still runs the release it was started on. To be rid of it:
        rm /etc/supervisor/conf.d/horizon.conf && supervisorctl reread && supervisorctl update
    Then, to remove what was left and give the app its files back:
        rm -rf /home/shop/releases/74 && cipi app fix-permissions shop
  ```

  With no such program, it says so and gives the `ps` line that shows what runs in the app and is not its user's.
- **Cipi had started a second Horizon next to that one.** Since 5.9.0 `cipi deploy` switches Horizon on when `laravel/horizon` is installed, the queues are on Redis and "no worker is configured" — read in Cipi's own file of the app, where a program written by hand elsewhere does not show. Two Horizon on the same queues, one of them root's and on an old release. With such a program the deploy now starts nothing and says which it is, once, with the two commands that hand Horizon to Cipi (`rm … && supervisorctl reread && supervisorctl update`, then `cipi worker horizon enable <app>`). An app where both already run is in `cipi pending`, below.
- **A failure after the switch that is not the cleanup** (the workers' restart) is still a failed deploy, and no longer says "Nothing was published": "Release 86 is live all the same: Deployer stopped after the switch", and the mail says "Release live: 86".
- **`job-working-directory: error retrieving current directory: getcwd: cannot access parent directories: No such file or directory`**, once before every pipeline — hundreds of lines over a deploy — when `cipi` was started from a folder that is no longer there: a release a deploy cleaned up, or one removed by hand, under the shell that typed the command. Through `sudo` bash has no `$PWD` to fall back on. `cipi` moves to `/` when its folder is gone; the one `shell-init:` line bash prints as it starts is bash's.
- **In the mails of a deploy**, "Previous release:" and "Release still live:" were glued to the end of the line before them (`…/deploy.logPrevious release: 83`).

### Added

- **`cipi pending`** lists a Supervisor program that runs something of an app from a file that is not Cipi's, as root or as another user: which, from which file, its command, and what to run. So does its daily mail, and the panel where it shows what is pending. One run as the app's own user breaks nothing and is not listed.
- **`cipi worker list <app>`** shows them all under its table, as "Not Cipi's", each with the user it runs as.

### Notes

- **On a server in that state**: remove the program first (`cipi pending` gives the command; `supervisorctl update` stops it, after the job in hand), then what it left — `rm -rf` of the releases the deploy names, `cipi app fix-permissions <app>` — and deploy. In the other order the folder is back before the deploy.
- **`tests/verify-deploy-cleanup-refused.sh`** (55 checks; 37 fail on the commit before). `cipi deploy`, `cipi pending`, `cipi worker list` and `cipi-app-deploy` (the deploy of a push) run for real on a copy of `cipi` and `lib/` whose system paths are a folder, with a stand-in for `sudo` and one for Deployer that prints the tasks of a deploy, makes a release current and ends as each case asks: through, refused on its cleanup (one release, two, with and without the program), failed after the switch, failed before it. As root the app is the user `nobody`, so that "whose the files are" is asked of files that really are root's.
- **`tests/verify-pool-sized-to-server.sh`** (71 checks; 49 fail on the commit before). `cipi app limits` and `cipi nginx set` run for real on a copy of `cipi` and `lib/` whose system paths are a folder, on a server that says it has 2, 4, 16 or 64 GB: the cap and what is said of it, `--force` from the shell and from the panel, the pool and the vhost as they are written, the request timeout set, put back and refused, an Octane app, `cipi.yml`, the two tables of the database (lib/ and setup.sh, the same answer for every 256 MB up to 140 GB). **No nginx and no PHP-FPM read the files**: that nginx accepts the vhost with the app's `client_max_body_size`, and that PHP-FPM accepts every set of spares (the test checks the rule PHP-FPM states, for every pool of 1 to 2000 children), is not something this test saw them do.
- **`tests/verify-5.21.0.sh`** checked the sentence `cipi app limits` says over the limit: it has the new one.
- **An app with none of the new settings gets the bytes it got**: the vhost, the pool and the Octane fallback of eight kinds of app (Laravel, with limits, WordPress, Symfony, custom, Octane, with directives of its own) were written by the code before and by this one on a server with 3900 MB, and compared.
- **64 MB a child is a fixed figure**, not what the pools of the server measure: the request suggested the RSS that Cipi's metrics record, with 64 MB as the fallback. A cap that moves with last week's traffic would give a different answer to the same command on two days; `--force` is there for the app that is known to be lighter.
- **The database's lines that were there are as they were**, and by them a server sold with 16 GB gets a buffer pool of 2G, not 4G: it reports about 15900 MB to `free`, and the 4G line starts at 16384 (so 512M with 4 GB, 1G with 8). The lines that are new start an eighth under the round number (28672 MB for 32 GB) and do reach the server they are for. Moving the old ones the same way would double the buffer pool of every new 4, 8 and 16 GB server: not done here.
- **Not in the panel, the API, the SDK or cipi-cli**: `--request-timeout`, `--force` and a cap over 50 are the server's command and `cipi.yml`. None of those repositories is touched by this.
- **`tests/verify-false-test-last-command.sh`** (58 checks; 29 fail on 5.32.0). The commands of the two reports run for real — `cipi monitor set disk`, `cipi php entry`, and with them `cipi ini list|get`, `cipi service status php` and `cipi zt tcp add` — on a copy of `cipi` and `lib/` whose `/etc`, `/home`, `/opt` and `/var/log` are a folder; the other functions are called the way cipi calls them, under `set -euo pipefail`. Then every script of `lib/`, `scripts/`, `cipi` and `setup.sh` is read, as `bash --pretty-print` prints it (nothing is run), and the test fails if a function that is called on a line of its own, a `$(…)` assigned on one, or a file ends in `[[ … ]] && command` or `(( … )) && command`. It does not see a command that is not a test before the `&&` (`systemd_unit_exists … && echo`, the one of `cipi service`), and it leaves alone the functions that are only ever asked — `if valkey_has_instance`, `x=$(_pkg_up_current) || x=""` — where the status is the answer.
- **Not run on a real server.**

---

## [5.32.0] — 2026-12-10

**The database, the cache and the queues of an app can move to AWS: RDS, ElastiCache (Valkey) and SQS, from its Cipi server.** One RDS instance and one ElastiCache instance per server are shared by the apps, as MariaDB and Valkey are on the server: each app gets a database, a user and a password of its own, or `--dedicated` an instance of its own. The engine is the server's — MariaDB, MySQL or PostgreSQL, the same version — so the move is a dump and a restore, in maintenance mode. With Lambda (5.31.0) the functions reach them too. Third part of RFC 0001 (`rfcs/0001-aws-resources-and-lambda.md`, §18). Panel and API: cipi/api 1.60.0, cipi/gui 4.25.0. Also: **CrowdSec, cloudflared, Tailscale and NetBird are patched every night** (#628), and **CrowdSec can run without its rescue listener** (#627).

### Added — `cipi aws database|cache|queues`

- **`cipi aws database <app> on [--dedicated] [--class=db.t4g.micro] [--storage=20] [--no-copy|--replace] [--force] [--no-wait]`**: the app's database copied to RDS and used there.
  - On first use the shared instance (`cipi-<instance>-db`, or `-pg` for PostgreSQL) is created: encrypted, private, deletion protection on, 7 days of automated backups, storage that grows up to five times.
  - The app gets a database and a user of its own, with the same names as on the server. The master password stays in the vault (`aws-data.json`, root only).
  - Laravel goes into maintenance (`php artisan down`) while the data moves. DEFINER clauses are left out, so triggers and routines belong to the app's user.
  - After the copy, `.env` points at RDS, the cached config is rebuilt, and the workers, Octane, Reverb and Lambda restart with it.
  - Laravel reaches MariaDB and MySQL over TLS with the RDS CA (`MYSQL_ATTR_SSL_CA`, installed in `/usr/local/share/cipi`) and PostgreSQL with `DB_SSLMODE=require`.
  - Symfony gets a `DATABASE_URL`. WordPress gets `DB_HOST` as `host:port`; WordPress and Symfony have no maintenance mode, so copying them needs `--force`.
  - **`off --yes`** goes back to the database on this server, which was left as it was. What was written on RDS since then stays there, and the command says so.
  - A later `on` refuses to copy over the tables RDS already holds: `--no-copy` uses them as they are, `--replace` copies over them.
  - `--no-wait` starts the instance and returns; the same command finishes the move once it is available (the panel does this).
- **`cipi aws cache <app> on [--dedicated] [--class=cache.t4g.micro] [--sessions|--no-sessions] [--no-wait]`**: cache, and with `--sessions` sessions too, on ElastiCache for Valkey.
  - The instance has one node, cluster mode off (Laravel's queues and Horizon work as on the server), TLS in transit and encryption at rest.
  - Its user group's `default` user can do nothing. On a shared instance the app's own user reaches only its keys and channels (`cipi_<app>:`, through `REDIS_PREFIX` and `HORIZON_PREFIX`), without FLUSHALL, FLUSHDB, KEYS or CONFIG; on a dedicated one it reaches everything.
  - Laravel gets `REDIS_URL=tls://…` and `CACHE_STORE` (`CACHE_DRIVER` before Laravel 11); Symfony gets `REDIS_URL=rediss://…`.
- **`cipi aws queues <app> on --names=default,pdf`**: jobs on SQS queues of the app's own, `<queue>-cipi-<app>`.
  - Each queue has a dead-letter queue after 5 receives and a 15-minute visibility timeout.
  - The app's IAM user, and its Lambda role, may use those queues and no others.
  - Laravel gets `QUEUE_CONNECTION=sqs`, `SQS_PREFIX`, `SQS_QUEUE` and `SQS_SUFFIX`, so `onQueue('pdf')` reads `pdf-cipi-<app>`. Symfony gets `MESSENGER_TRANSPORT_DSN` and `SQS_<NAME>_DSN`.
  - Laravel's workers of those queues run `queue:work sqs`, and so does a worker added later. `off` brings them back to `database`.
  - Refused with Horizon, which is Redis only.
- **`status`, `destroy --confirm=<app>`** for each.
  - `destroy` of a database keeps a last dump in `/var/backups/cipi-aws` (and a dedicated instance a final snapshot).
  - Refused while in use, and refused from the panel.
- **`cipi aws instances [--json]`**: the RDS and ElastiCache instances of the server and the apps on each, with a reminder that they cost by the hour.
  - **`cipi aws instances destroy <id> --confirm=<id>`** deletes one no app uses: deletion protection off first, then a final snapshot.
- **The network**: two private `/27` subnets in two zones of the server's VPC (RDS and ElastiCache ask for two), a route table with no way out, and a security group.
  - The group lets in this server, and the subnet of its Lambda functions when there is one, only on the ports in use. `cipi serverless setup` and `uninstall` update it.
  - Nothing has a public address. `cipi aws uninstall` deletes it once no instance is left.
- **IAM**: **`cipi aws policy`** prints a fourth policy, **`cipi-server-data`**, to attach to the role.
  - It covers `cipi-*` RDS and ElastiCache resources, `*-cipi-*` queues, the service-linked roles of RDS and ElastiCache, and network deletes only where a Cipi server tagged the resource.
  - The boundary gets `AppQueues`: the apps use `*-cipi-*` queues and never create or delete one. `queues on` refuses a boundary without it and says how to update it.
- **Backups and restores**: a backup of an app whose database is on RDS dumps it from RDS, with the profile's excluded tables. `cipi backup restore` puts it back there too.
- **`cipi.yml`**: `aws.database` (`true`, or `dedicated`, `class`), `aws.cache` (`true`, or `dedicated`, `class`, `sessions`), `aws.queues` (a list), planned and applied like the rest of the file.
  - A database left out of the file blocks instead of going back silently.
  - The deploy-time apply (`--auto`) never moves a database and never creates an instance: it says to run it yourself.
- The panel may run `aws database|cache|queues *` and `aws instances [--json]` (sudoers); `destroy` and `instances destroy` stay the server's shell. `cipi help aws`, completion.

### Fixed — CrowdSec, cloudflared, Tailscale and NetBird never got security updates (#628)

They come from their vendors' apt repositories (packagecloud.io/crowdsec, pkg.cloudflare.com, pkgs.tailscale.com, pkgs.netbird.io). unattended-upgrades only takes Ubuntu's security origins, `cipi autoupdate` did not know them, Cipi starts cloudflared with `--no-autoupdate`, and `cipi pending` did not name them. So they stayed on the version installed when the feature was turned on, and these are the tools that guard the server and give access to it.

- **`cipi autoupdate`** has four more components: `crowdsec`, `cloudflared`, `tailscale` and `netbird`.
  - Each is patched every night only while its feature is on: CrowdSec installed, Cloudflare Zero Trust enabled, or the server's mesh network. A cloudflared or a Tailscale installed for something else is left alone.
  - Only the tool's own packages are upgraded, with `--only-upgrade`, from its own repository (only that index is read). Cipi's configuration files are kept.
  - Cipi restarts what the package left on the old binary, such as its own cloudflared unit, and only that: a unit the package restarted is not restarted twice.
- **The way in is checked, not only the service.**
  - cloudflared must register its connections to Cloudflare again.
  - Tailscale or NetBird must be back on its network.
  - CrowdSec's engine must answer, and its bouncer must run (it punches the rescue port through again).
- **A tool that does not come back within a minute is put back on the version it had**, from the same repository. With port 22 closed behind a tunnel or a mesh, an update that broke it would lock everybody out.
  - The failure is notified as urgent (`security_upgrade_fail`), and the nightly run tries again the next night.
  - An upgrade that works is notified as `security_upgrade`.
- **`cipi pending`** names an update waiting where the automatic update of one of the four is off, and one whose last automatic update failed (the tool then still runs the version it had).
- **Upgraded servers.** The migration keeps the four off on a server where automatic updates were switched off for every component, since that server is patched by hand. Elsewhere they are on, like any component nobody decided about.
- `cipi autoupdate` lists them (`not in use` while their feature is off). `cipi help updates` and completion name them.
- unattended-upgrades still does not touch them: a tunnel or a mesh client is restarted only together with its check.

### Added — CrowdSec without the rescue listener (#627)

`crowdsec enable` always started the rescue listener: a root HTTPS service on a port in 47000–47999, open in UFW and exempted from the bouncer's DROP chain, with a working token in the notification mailbox. An operator who has another way back in after a ban does not need it.

- **`cipi crowdsec enable --no-rescue`**, and **`cipi crowdsec rescue off`** for a server where CrowdSec already runs. Either one leaves no listener, no UFW rule, no hole in the bouncer's chain, no token, no certificate, and no mail carrying a token. The bouncer is restarted so that its table is rebuilt without the hole. `cipi crowdsec rescue on` (or `enable --rescue`) brings the listener back with a new token, mailed.
- **The default is unchanged**: `enable` with no flag starts the listener, as before.
- **Turning it off is refused unless there is another way back after a ban.** CrowdSec drops every packet from a banned address, the panel's included. Any of these counts:
  - Tailscale or NetBird running (`cipi zt tailscale|netbird`);
  - SSH through the Cloudflare Tunnel (`cipi zt ssh`);
  - an address someone allowlisted with `cipi crowdsec allow` or `--allow` (the panel's own address when the panel turns it off, an office, a VPN). Localhost does not count: a panel on the same server is no way back.

  The SSH session that `enable` allowlists on its own is recorded and does not count, because it is where you happen to be. Without any of these, **`--console-access`** states that the provider's console is the way back.
- **The choice is kept.** A later `enable` without a flag, and `self-update`, leave the rescue off. `rescue token` and `rescue rotate` refuse while it is off.
- **`cipi crowdsec status`** shows `off (by the operator, since …)` and the ways back, and warns when there is none.
- **`cipi firewall status --json`** gives `rescue: "off"`, `rescue_off`, `rescue_console_access` and `recovery` (the ways back, each with `kind` and `detail`), even before CrowdSec is installed, so the panel can offer the choice.
- **The panel may run `crowdsec rescue on`, `rescue off` and `rescue off --console-access`** (sudoers). `rescue token` and `rescue rotate` stay on the box.

### Changed

- `cipi aws status [<app>] [--json]` and `cipi aws doctor <app>`:
  - they show the database, cache and queues of an app, and the instances of the server;
  - the doctor checks that RDS and ElastiCache answer, and that the app has a Redis client and the SQS packages (`aws/aws-sdk-php`, `symfony/amazon-sqs-messenger`).
- `apps-public.json` lists the database, cache and queues of an app, never a password.
- `cipi serverless`: the package carries the RDS CA, and on Lambda `MYSQL_ATTR_SSL_CA` points at it. The functions' role reaches the app's queues.

### Tests

- `tests/verify-aws-data.sh` (59 checks): the policies and their size, names within ElastiCache's limits, the lines each framework is given, the workers' connection, the CA in the Lambda package, `cipi.yml`, help, completion, the panel's sudoers (with `visudo`).
- `tests/verify-aws-data-flow.sh` (82 checks, root in a throwaway container) runs against the stand-in AWS CLI and stand-in database clients, with real app users:
  - the network;
  - database on and off with `.env` back byte for byte, the copy and its maintenance, `--replace` and `--no-copy`;
  - backups and restores through RDS, PostgreSQL, WordPress;
  - shared and dedicated caches and `--no-wait`, queues with their dead-letter queues and workers;
  - the `cipi.yml` plan, destroy, `instances destroy`, uninstall.
- `tests/verify-aws.sh`: the boundary's `AppQueues` and the new `cipi.yml` keys.
- `tests/verify-aws-flow.sh`: `policy --json` gives the fourth policy and the boundary's `AppQueues`; a classic WordPress still gets no `.env` from `cipi aws mail|storage`.
- `tests/verify-5.32.0-issues.sh` (79 checks), for #628 and #627:
  - which tools are in use, upgrades with their checks, a unit not restarted twice, the rollback and its notification, apt refusing;
  - `cipi pending`, `cipi autoupdate`, the migration against the real vault;
  - the ways back after a ban, `rescue off` and `on`, `enable --no-rescue`, the kept choice, status, `firewall status --json`, sudoers (`visudo`).
- `tests/verify-5.10.0.sh` and `tests/verify-5.14.0.sh` follow the two changes: the longer list of components, and the panel's `crowdsec rescue on|off` (never the token).

---

## [5.31.0] — 2026-12-10

**A Laravel app can run on AWS Lambda, from its Cipi server.** Some routes — the PDF that takes 40 seconds, the export that eats the CPU — or the whole app behind CloudFront, with Bref's runtime. The server keeps the state: the database, Valkey, the queues and the scheduler stay where they are, and Lambda reaches them on the server's private address. Every deploy and every rollback moves Lambda with it. Second part of RFC 0001 (`rfcs/0001-aws-resources-and-lambda.md`), on top of `cipi aws` (5.30.0). Panel and API: cipi/api 1.59.0, cipi/gui 4.24.0. Also: **`cipi ban lift <IP> --from=recidive`**, one ban lifted at a time, and `cipi ban check <IP>`.

### Added — `cipi serverless`

- **`cipi serverless enable <app> --mode=offload --routes=/pdf/,/exports/ [--memory=1024] [--timeout=30] [--concurrency=10]`**: those prefixes on Lambda, everything else on nginx as before. nginx sends them to **`cipi-lambda-proxy`**, a local service of its own user behind a socket only root and www-data can open, which invokes the function through the Lambda API with the key of an IAM user that may only invoke `cipi-*` functions. Every header reaches the app — its own bearer tokens and basic auth included, which a function URL with IAM auth would have taken for its signature — and binary answers (a PDF) come back byte for byte. Requests up to about 4 MB; up to 900 seconds; the concurrency reached answers 503.
- **`cipi serverless enable <app> --mode=primary [--assets=build,favicon.ico] [--routes-vps=/exports/] [--origin=<host>]`**: the whole app behind **CloudFront → API Gateway → Lambda**, the assets of `public/` from S3, some prefixes and Let's Encrypt back to nginx on the server. The certificate (ACM, us-east-1, the app's domain and aliases) is validated by DNS: `enable` prints the records, and the distribution is created once it is issued. **`cipi serverless cutover <app>`** checks the distribution and the app's healthcheck through it, then prints the CNAME records to move; **`cipi serverless failback <app>`** prints the records back to the server, which always has the current release. Up to 28 seconds per request (API Gateway).
- **`cipi serverless setup [--nat=instance|gateway]`**, or the first `enable`: in the server's VPC and zone, a private `/26` for the functions, their security group, and one added to the instance; outbound traffic through the server (source/destination check off, `MASQUERADE` in UFW's `before.rules`, no extra cost) or through a NAT gateway; the server's bucket (`cipi-lambda-<hex>`, private, old code expiring after 14 days). The database, Valkey and a local mail server are reached through `systemd-socket-proxyd` on the private address — nothing changes in their configuration, their users or their grants — and UFW opens those ports to the functions' subnet only.
- **Deploys**: the release live on EC2 is packaged (no `.git`, `node_modules`, `tests/`, `.env`, cached config or symlinks; Bref's `intl`, `apcu` and `redis` turned on when the app uses them), uploaded, given to the function on `$LATEST`, **checked there** (the app's healthcheck, or `/`), then published as a version and put on the alias `live`. A release that does not answer is not published: the routes keep the version they had, and the failure is notified (urgent). A release that already has a version moves the alias only: **`cipi deploy --rollback`** moves Lambda back in a second. `cipi deploy`, push deploys (one sudoers rule per app) and rollbacks do it; **`cipi serverless deploy <app> [--force]`** by hand.
- **Secrets**: the `.env`, read by the app's own `vlucas/phpdotenv` as the app's user (quotes and `${APP_NAME}` as Laravel reads them), goes to **SSM Parameter Store** (SecureString, `/cipi/<app>/<KEY>`); the function's environment has `bref-ssm:` references, which `bref/secrets-loader` resolves at cold start. Settings that are never secrets stay inline, Lambda's own names (`AWS_ACCESS_KEY_ID`…) are left out — the function's role has the app's SES and S3 — and `127.0.0.1` becomes the server's private address. Refused above Lambda's 4 KB, with the largest names. **`cipi serverless env sync <app>`** after a change to `.env`.
- **IAM**: each app's functions run with a role of their own, `cipi-<app>-lambda`, carrying the boundary: their logs, their network interfaces, their own parameters, and the app's SES and S3 when `cipi aws` attached them. **`cipi aws policy`** prints the boundary with five `Lambda*` statements and a third policy, **`cipi-server-lambda`**, to attach to the role: roles created only with the boundary and passed only to Lambda, never their boundary, policies or trust changed; only the network resources Cipi tagged deleted; only this instance modified. `setup` refuses a boundary without the Lambda statements and names the missing ones.
- **`cipi serverless status [<app>] [--json]`**, **`doctor <app> [--mode=primary] [--json]`** (Bref 3 and its two packages, Laravel 10+, a PHP that Bref has a layer for — read from the release's `vendor/bref/bref/layers.json`, so a new PHP works once Bref ships it — sessions and cache not on files, no SQLite, the size of `vendor/`, a `.env` changed since the last sync, Livewire uploads and `trustHosts` in primary mode), **`logs <app> [--since=1h] [--follow] [--function=web|artisan]`**, **`run <app> -- <artisan arguments>`** (a console function, created the first time), **`eject <app>`** (a `serverless.yml` for plain Bref), **`disable <app>`** (functions, role, parameters, routes and CDN removed; refused while cut over), **`uninstall`** (refused while an app uses Lambda; it says what AWS still holds — Lambda keeps its network interfaces up to about 20 minutes — and is run again).
- **`cipi.yml`: `serverless:`** — `mode`, `runtime: bref`, `web.memory|timeout|concurrency`, `offload.routes`, `primary.assets|routes_vps|origin`; `serverless: false` turns Lambda off. Planned and applied like the rest of the file; `previews` and `queues` are refused as not available yet.
- The panel may run `serverless status|setup|doctor|enable|disable|deploy|env sync|logs|cutover|failback|eject` (sudoers); `run` and `uninstall` stay the server's shell. Notification triggers `serverless_change` and `serverless_deploy_fail` (urgent). `cipi help serverless`, completion.

### Added — `cipi ban`: lift one ban, see where an address is banned

- **`cipi ban lift <IP> [--from=<jail>|crowdsec]`**: lifts every ban of the address, in each fail2ban jail that holds it and in CrowdSec, as `cipi ban unban` did. With `--from` it lifts only one source. `--from=recidive` is what `fail2ban-client set recidive unbanip <IP>` did by hand. Other sources are `sshd`, any other jail fail2ban runs, or `crowdsec`. After one source is lifted, it says where the address is still banned, and for how long. An unknown jail is refused with the list of jails, and so is a range for a jail (fail2ban bans addresses). An unban fail2ban refuses is now an error, where it used to be reported as done. Lifting a ban in a jail also clears the address's record there (fail2ban's database), so its next ban starts short again (`bantime.increment`).
- **`cipi ban check <IP> [--json]`**: where an address is banned now — each jail, with since, until and what is left (from `fail2ban-client get <jail> banip --with-time`), and CrowdSec's decisions with their reason. recidive is explained: an address banned again and again within a day, kept out for a week.
- **`cipi ban list [--from=<jail>|crowdsec] [--json]`**: by jail, with what is left of each ban ("for good" when it never ends).
- `cipi ban unban <IP>` stays and is the same as `lift`. `cipi firewall status --json` gives, for each jail, `repeat_offenders` and `bans` with each address's times, next to `banned` as before. The panel may run `ban lift` and `ban check` (sudoers); `cipi help ban` (and `cipi help recidive`), completion.

### Changed

- **`cipi deploy`** and **`cipi deploy --rollback`** say what happened on Lambda in their notification; a deploy whose Lambda did not follow ends with an error (the EC2 release stays live).
- A prefix proxy or redirect on a Lambda route is refused; **`cipi app delete`** is refused while the app runs on Lambda; **`cipi sync`** leaves Lambda with the source server; `cipi aws uninstall` waits for `cipi serverless uninstall`.
- `apps-public.json` has the Lambda settings of an app (mode, routes, version, CloudFront domain), never a secret.
- **Install and update**: `setup.sh` and `cipi self-update` install the two Python helpers of `cipi serverless` (`cipi-serverless.py`, `cipi-lambda-proxy.py`) in `/opt/cipi/lib`, root's and 0600, and refresh the copy of a running Lambda proxy. **Migration 5.31.0** does the same on a server updated by an older `self-update`, which copies `lib/*.sh` only. Nothing is turned on.

### Tests

- `tests/verify-serverless.sh` (145 checks): policies, validator, the environment plan, the package, layers, CloudFront's configuration, `nginx -t`, the proxy through a real nginx with every signature checked by botocore, and the helpers reaching a server (setup, self-update, migration 5.31.0).
- `tests/verify-ban.sh` (53 checks): check, lift from one source or from all, `unban`, CrowdSec, list, the times in the firewall's status, with fail2ban-client, cscli and systemctl as stubs that keep state.
- `tests/verify-serverless-flow.sh` (74 checks, root in a throwaway container): setup, enable, deploys, rollbacks, a release that answers 500, env sync, run, primary with cutover and failback, both NAT modes, disable, uninstall — against a stand-in AWS CLI, with a real app user and the real phpdotenv.

## [5.30.0] — 2026-12-10

**What is done over SSH is recorded too, with who and from where.** Until now the audit trail of 5.29.0 had the panel's requests and the deploys; a change made with `sudo cipi …` in an SSH session was a line of `cipi.log` — what, not who, not from where. Now every change made through cipi, whatever the channel — SSH, the panel and the API, cron, systemd timers, a console — is a record of **`/var/log/cipi/actions.jsonl`**, root's and hash-chained: the user PAM logged in, **the SSH key that opened the session** (several people share the admin user, each with a key of their own), the address of the session, the origin, the command without its secrets, the app. **`cipi audit`** reads it; the panel's Audit trail shows it next to its own records (cipi/api 1.58.0, cipi/gui 4.23.0).

### Added

- **The ledger of actions** (`lib/actions-ledger.sh`): every `log_action` — what Cipi has always written to `cipi.log` when a command changes something, about 350 places — is also a record of `/var/log/cipi/actions.jsonl` (600, root): `seq`, `ts` (UTC), `host`, `event: cli.action`, `action` (the line of `cipi.log`), `command`, `app`, `origin`, `operator`, `sudo_user`, `ip`, `key`, `key_fp`, `pid`, `prev` (the SHA-256 of the line before it).
  - **Who and from where are read by root from `/proc`**, never taken from the caller: the process chain above `cipi` gives the **origin** — `ssh` (an `sshd`/`sshd-session` above), `api` (www-data above: the panel's API, whose own trail says which token and who was signed in), `cron`, `systemd` (a timer), `console`, `local`; the **audit login uid** PAM set at login gives the **operator**, who is behind `sudo` even after `sudo -i`; `SSH_CONNECTION` of a process of the session gives the **address**; `SSH_USER_AUTH` (`ExposeAuthInfo`, which Cipi sets) gives **the key**: its comment in `authorized_keys` and its fingerprint.
  - **The command without its secrets**: the command and its subcommand, the app, domains, addresses, numbers, versions, paths and short words are kept; a value after `=` only for flags that never carry one (`--php=`, `--days=`, `--domain=`, `--host=`…, else `--password=…`); `KEY=VALUE`, a key with spaces, what follows `github-token` or `password` — `…`. `cipi git github-token ghp_…` is recorded as `cipi git github-token …`.
  - The app is named before the command runs, so `cipi app delete shop` still says `shop`.
  - **Never in the way**: a record is written inside `|| true`, outside the ERR trap; a ledger that cannot be opened, or no `jq`, skips the record and the command goes on. About 35 ms a record; who and from where are worked out once per command.
  - Each record goes to syslog as **`cipi-cli`** (authpriv): `auth.log`, and `/var/log/cipi/audit.log` through Cipi's rsyslog rule — next to the panel's (`cipi-api`), the deploys' and the seal's — so log forwarding keeps a copy off the server.
- **`cipi audit [--days=7] [--app=] [--origin=ssh,cron] [--not-origin=api] [--operator=] [--page=] [--per-page=] [--json]`** (`lib/audit.sh`): the changes of the period, newest first — when, origin, who (with the key), from where, what. `--operator=` matches the login user, `sudo` user or the key's name. `--json`: `{data, meta: {page, per_page, total, days, ledger}}`, what the panel API reads.
- **`cipi audit verify [--json]`**: the chain, record by record — intact (`records`, `first_seq`, `last_seq`), or broken at a line and why (a record changed, removed, a sequence that jumps). Exit 1 when broken, except with `--json`: the document says so. `cipi_ledger_verify` checks a ledger of years in a second with python3, line by line without it.
- The panel API may run `cipi audit` (sudoers: read-only). `cipi help compliance` (and `cipi help audit`) and the completion have it.

### Changed

- **`cipi compliance admin_audit`** verifies the ledger: the changes of the period by origin (`ssh 3, api 12, cron 2`), the chain — **a record changed or removed is a fail** — and the period's records in the evidence bundle (`evidence/admin_audit/actions.jsonl`). No ledger yet: a warning, with what to run.
- **`cipi compliance timeline`** reads the ledger: every change with who and from where, its command and origin. `cipi.log` is read only for what happened before the ledger began, so nothing is there twice.
- **The rsyslog rule** (`/etc/rsyslog.d/30-cipi-audit.conf`) copies `cipi-cli` too.

### Added — AWS: SES and S3 for an app

**An app can send its mail through Amazon SES and keep its files on S3**, on a Cipi server running on EC2: Cipi creates the identity and the bucket, gives the app an IAM user of its own, and writes the settings Laravel, Symfony and WordPress already read. First phase of RFC 0001 (database, cache, queues and Lambda come later).

- **`cipi aws policy [--json]`**: the two IAM policies to create in the console — **`cipi-app-boundary`**, the most any app of the server can ever do, and **`cipi-server`**, the instance role's — and the role to attach. **`cipi aws install`**: checks the role and the boundary, installs the AWS CLI (x86_64 or arm64), and adds **the metadata guard**: a UFW rule lets only root reach `169.254.169.254` (and `fd00:ec2::254`), checked with a real request made as another user. The role is Cipi's, never the apps': on a server with several apps, a plugin of one could otherwise take its credentials and reach the others' buckets and mail.
- **One IAM user per app**, `cipi-<app>` under `/cipi/`, with a policy naming only its own identity and bucket. The role may create these users only with the boundary and may neither remove nor change it, so even root on the server cannot give an app more than SES sending and `cipi-*` buckets. Its secret is kept in the vault, written only where the framework reads it, never in `cipi.yml`, a log, the ledger or an answer of the API. **`cipi aws keys <app> rotate`**.
- **`cipi aws mail <app> on --domain=<d>`**: an SES domain identity (`<d>` is one of the app's domains or a parent of one), the DKIM records to add, the sandbox state of the region. `off` gives the app its own mail settings back; the identity stays.
- **`cipi aws storage <app> on [--public=avatars/,media/]`**: a bucket of the app's own, `cipi-<app>-<random>`, with versioning (old versions kept 30 days), ACLs off, HTTPS only and public access only for the prefixes given. `sync --from=<folder in ~/shared> [--to=<prefix>]` copies existing files, never deleting on either side. `off` puts the app back on its local disk; the bucket stays.
- **What each framework is given**: Laravel `MAIL_MAILER=ses`, `FILESYSTEM_DISK=s3`, `AWS_BUCKET` and the keys in `.env`; Symfony `MAILER_DSN=ses+api://…` (the secret percent-encoded) and `AWS_BUCKET`; WordPress, Cipi's lines in `wp-config.php` for WP Offload SES and WP Offload Media (written as the app's user, checked with `php -l`); Bedrock and Radicle the keys in `.env` and the `Config::define` lines to add. Every `.env` key Cipi sets keeps its earlier value, restored by `off`; keys an app already uses for AWS of its own are not replaced without `--force`, refused before anything is created.
- **`cipi aws status [<app>] [--json]`** and **`cipi aws doctor <app> [--json]`**: what is attached, the DKIM records, the sandbox, the packages and plugins the code still needs.
- **`destroy --confirm=<app>`** deletes an identity only if Cipi created it and no other app uses it, a bucket only when it is empty. `off`, and `cipi.yml`, never delete.
- **`cipi.yml`: `aws.mail.domain` and `aws.storage[.public]`**, planned and applied like the rest of the file; `aws.database`, `aws.cache` and `aws.queues` are refused as not available yet.
- The panel API may run `cipi aws` (sudoers): status, policy, install, doctor, mail, storage, keys. **Deleting stays the server's**: `destroy` and `uninstall` refuse www-data. `apps-public.json` carries an app's user, key id, mail and storage, never the secret. `cipi help aws` and the completion have it; the ledger shows `--public=` and `--confirm=`.
- **Backups**: the AWS CLI is downloaded for the machine's architecture — arm64 (Graviton) servers got the x86_64 build.
- **Tests**: `tests/verify-aws.sh` (the IAM policies, what each framework is given, the `wp-config.php` lines run by PHP, the UFW rule, the validator, the sudoers) and `tests/verify-aws-flow.sh` (end to end against a stand-in AWS CLI with real Linux users for the apps: `.env` and `wp-config.php` back byte for byte after `off`, the IAM user created with the boundary and deleted when nothing is left, keys of the app's own refused without `--force`, `destroy` refused from the panel and for a bucket with files). Not yet run against AWS itself: `install` with UFW and the instance metadata wants a throwaway EC2 instance first.
- Companion: cipi/api 1.58.0, cipi/gui 4.23.0, cipi/sdk, cipi-cli and the docs (`aws`).

### Security — backups staged where any local user could read them

**`cipi backup run` staged every archive and database dump in `/var/tmp/cipi-bk-<profile>-<time>`** — the default temp folder — made with `mkdir -p` under root's umask: the folder `0755`, every `files.tar.gz` and `.sql.gz` `0644`. Anyone with a shell as one app user (a vulnerable plugin, an RCE in one site) could read **every other app's dump, `shared/.env` and `APP_KEY`** for as long as a run lasted — 48 times a day with a profile every 30 minutes; `encrypt: true` encrypted them only after they had been written there. The name was predictable (the profile, the time to the second, the schedule in `/etc/cron.d`), and `mkdir -p` takes a folder that is already there: **an app user could make it first**, and root wrote every backup in it — to be read at leisure, or an archive replaced before it was encrypted and sent, and restored later into the victim app. A run that stopped half-way (disk full, OOM) left its dumps there. **`cipi backup fetch`** decrypted a run into `/var/tmp/cipi-restore-<profile>-<time>`, `0755`/`0644`, and left it. Isolation between the apps of a server is in the scope of `SECURITY.md`; a server with one app was not exposed.

- **Staged in a folder of root's alone**: `mktemp -d` — `0700`, a name with the run's PID and ten random characters, which nobody can guess nor make first — and **every file written `0600`** (umask 077 for the run, the local copy included). `cipi backup verify --deep` downloads into one too. Every step of a run already ran as root — `tar`, the dumps, the AWS CLI, `sftp` with the destination's key — so nothing loses access; on an SFTP destination the files now arrive `0600` (`sftp` copies the mode), `0644` before.
- **`cipi backup fetch`**: a folder `0700` (`cipi-restore-<profile>-<time>-<random>`), files `0600`, from the local copy as from a bucket or an SFTP server. **`--dest=`** that does not exist is made `0700`; one that exists must be root's and writable by root alone — refused otherwise, before anything is copied. A timestamp that is not one (`YYYY-MM-DD_HHMMSS`) is refused.
- **The temp folder itself is checked**: root's, and — if others, or a group that is not root's, may write in it — sticky, as `/var/tmp` is. One an app user owns, or a `0777` folder without the sticky bit (a share mounted with `dir_mode=0777`), would let a staging folder be moved away and replaced between two writes: `cipi backup run` refuses it, says so and notifies (`backup_fail`), and **`cipi backup configure --tmpdir=`** refuses it too; **the migration says so at the upgrade**, not at the next night's run. A temp folder that cannot be used no longer makes `/cipi-bk-…` at the root of the disk.
- **What a run that stopped half-way left is removed by the next run**: root's staging folders whose run is no longer alive. A folder of those names that is not root's is never touched.
- **`cipi sync push`** sends the archive its own export wrote, and no other: there was a fallback to the newest `/tmp/cipi-sync-*.tar.gz` — a file any local user can put in `/tmp`, sent to the target and imported there as root.

### Changed — what a PHP vhost hands out ([#618](https://github.com/cipi-sh/cipi/issues/618))

Suggested by [donniewr](https://github.com/donniewr).

- **Files a web root must never serve answer 404** in the vhost of a **custom** app — its web root is `htdocs`, the project itself — and of a **WordPress** app: database dumps (`.sql`, `.sql.gz|bz2|xz|zst|zip`), backups and editors' copies (`.bak`, `.old`, `.orig`, `.save`, `.swp`, `.swo`, `~` — a `wp-config.php.bak` or a `config.php~` is the source, with its passwords, as text), logs (`.log`, PHP's `error_log`, WordPress's `wp-content/debug.log`), `.ini`, `.dist` and `.lock` files, `composer.json` and Composer's `auth.json`, **PHP under `vendor/` and `node_modules/`** and `vendor/composer/` (PHPUnit's `eval-stdin.php` runs whatever it is sent — a plugin's own `vendor/phpunit/` too). Until now only dotfiles and `cipi.yml` were refused. Written before the locations that run PHP — nginx takes the first regex location that matches — and **404, not 403**: nothing is said to exist. A custom app with a list of its own (`cipi php entry`) has them right after the files it names: a file the operator named runs, even under `vendor/`. A site's own assets under `vendor/` or `node_modules/` (a Bootstrap theme, jQuery) are served as before, and so is a **`.sh`**: an installer for `curl … | bash` is one. Laravel and Symfony serve `public/`, and their vhosts do not change.
- **Vite's build of a Laravel app is kept by the browser**: in the PHP-FPM and the Octane vhost, `expires max` for the files of `/build/assets/` **whose name carries a hash** — `app-BqKz3Lx9.js`, `app-4f2a91c3.css`: a dash, eight characters with a digit, a capital or an underscore among them, a static extension — so the browser asks for none of them again, and a new build brings new names. A build set up to keep its names (`app.js`, `app-settings.js`) gets no lifetime, PHP there goes where it went, and a file that is not there goes where it went too (`index.php`, or Octane). A regex location: a `^~` prefix of the app's (`cipi proxy`, `cipi redirect`) still wins, and no two can clash. `expires`, not `add_header`: the server's security headers still apply there. Behind the app's basic auth when it has one; the access log keeps these requests (CrowdSec and the metrics read it). An app whose own directives (`cipi nginx edit`) already name `/build/assets` keeps them.
- **Nothing else gets a lifetime**, as the issue's own follow-up warned: a stylesheet or a script that keeps its name — a custom app, a theme that does not version its files — would stay old in visitors' browsers for the days given after a deploy. A site that versions its files may add a lifetime of its own with `cipi nginx edit <app>`.

### Notes

- **Migration 5.30.0**: the rsyslog rule rewritten and rsyslog restarted — only if it changed; a rule rsyslog refuses is taken out again. The ledger is created, 600, and its first record is the migration's own (`AUDIT LEDGER STARTED`). **What earlier backups left in the temp folder** (`cipi-bk-*`, `cipi-verify-*`, `cipi-restore-*`) is made root's alone, and a run's or a verify's untouched for a day removed; a fetched run is the admin's — kept, and named; **a folder of those names that is not root's is named, never touched** — another user made it, perhaps to catch a backup: look inside. The local backup folder is made root's alone again. **The vhost of every PHP app is written again** (#618) — nginx -t refuses them: every one is put back; nginx -t failing before anything is written: none is written, and it is said. **A backup temp folder that runs will refuse is said.** No app restarts, nothing is deployed, no log is deleted or shortened.
- **What happened before this version** is in `cipi.log` (what) and `auth.log` (sudo and SSH logins: who, from where), not in the ledger.
- The ledger is not rotated, like `deploys.jsonl`: a chain is checked from its first record. It is a few hundred bytes a change.
- **Root can rewrite any file on the server**: the chain proves nothing older than the newest record was changed, and the syslog copy — forwarded off the server — is what makes that hold against root too.
- **Tests**: `tests/verify-5.30.0-audit.sh` (71 checks) — the command without its secrets (a token after `github-token`, `--password=`, `KEY=VALUE`, a key with spaces; domains, addresses, versions, the app kept); who and from where from a `/proc` tree built for the test (`sudo cipi` over SSH with two keys in `authorized_keys`, the panel's PHP as www-data, cron, a systemd timer); records chained, 600, `cipi.log` still written; a ledger that cannot be opened and no `jq` never stop the command nor fire the ERR trap; `verify` intact, a record edited, one deleted, without python3; `cipi audit` filters and pages; the sudoers, the rsyslog rule, the completion, the help; `admin_audit` intact, broken, missing; the timeline with the ledger and `cipi.log` before it. `tests/verify-5.29.0-compliance.sh` takes the new rsyslog rule and an empty ledger. `tests/verify-5.30.0-backup-tmp.sh` (38 checks, as root, with `nobody` as the app user) runs a backup against the report's proof of concept — the staging folder `0700` and its files `0600` seen while the run is going, folders made beforehand by another user under the old name left empty, a temp folder of another user's or `0777` without the sticky bit refused (run and configure), a dead run's folder removed and a live run's kept, fetch from the local copy and from a bucket into `0700`/`0600`, a `--dest` of another user's or writable by others refused, a timestamp with `../` refused, a group-writable temp folder of root's group accepted and another group's refused, the migration's word on a temp folder runs will refuse; run against 5.29.0's `backup.sh` it fails 19 of them. `tests/verify-5.30.0-issue-618.sh` (33) loads the vhosts Cipi writes for a Laravel, a custom (with and without `cipi php entry`), a WordPress, a Symfony and an Octane app in a real nginx on 127.0.0.1 and asks for each file — with 5.29.0's vhosts `backup.sql`, `wp-config.php.bak`, `debug.log` and PHPUnit's `eval-stdin.php` came back 200 — checks which build names get a lifetime (hashed ones only) against PCRE, a `^~` prefix next to the regex, PHP under `build/assets`, and runs section 5 of the migration: every PHP vhost written again with its `php entry`, a Node app's left alone, all put back when nginx -t refuses them, none written when nginx -t failed already. `tests/verify-5.6.0.sh` reads the new staging folder's name. Every other suite as on 5.29.0.
- Companion: cipi/api 1.58.0 (the server's records in `GET /api/audit-log`, `X-Cipi-Actor-Ip`), cipi/gui 4.23.0 (the Audit trail with both, the browser's address, the filters lined up), cipi/sdk (`auditLog()->server()`, `actor_ip`), cipi-cli (`audit-log --source`).

---

## [5.29.0] — 2026-12-09

**What a server under NIS2 is asked to show, it shows.** `cipi compliance` maps every control to the measures of NIS2 Article 21(2) and to the Annex of its Implementing Regulation (EU) 2024/2690 — the one written for cloud, data centre and managed service providers — next to ISO 27001 and SOC 2, and its report has a NIS2 table and where the server stands against the levels of the CADA proposal, which is not law. Six new controls: the SBOM of every app, the audit trail of administrative actions, log retention, log integrity, incident readiness and data location.

**`cipi app sbom <app>`**: what a release is made of — Composer, Cargo, Go, npm, WordPress core, plugins and themes — read from the files the package managers left in it, as CycloneDX 1.6 or SPDX 2.3. From the panel, the API, the SDK and `cipi-cli` too.

**The logs that say who did what are kept, sealed and gathered.** `/var/log/cipi` has a logrotate rule of its own and is kept like `auth.log`; the rotated logs are sealed every night in a hash chain; the panel API's records (cipi/api 1.57.0) reach `/var/log/cipi/audit.log`, root's; `cipi compliance retention` sets how long each class of logs is kept, and `cipi compliance timeline` puts them in one chronology for the first hours of an incident, with the deadlines of NIS2 Article 23 and GDPR Article 33.

### Added

- **`cipi app sbom <app> [--format=table|cyclonedx|spdx] [--json] [--dev] [--release=<name>] [--output=<file|dir>]`** (`lib/sbom.sh`). Read from the release — `current`, `htdocs` for a custom app, or one kept in `releases/` with `--release` — never by running a package manager, never from the network; every file is read as the app user (`app_read`), so a lock file that is a symlink to a file of root's is "permission denied", not a file handed over.
  - **composer**: `vendor/composer/installed.json` (what is installed: Composer 2's `dev-package-names` tell the development packages apart), else `composer.lock` (`packages`, and `packages-dev` with `--dev`). purl `pkg:composer/<vendor>/<name>@<version>`, the licenses, the dist SHA-1 when Composer has one, the commit as `cipi:vcs-ref`.
  - **cargo** (Laravel Rust): `Cargo.lock` — every crate with a source (the repository's own are the app), its SHA-256 checksum, a git crate's commit.
  - **go** (Laravel Go): `go version -m bin/app` — the modules inside the binary that is serving and the Go it was built with (`stdlib`, what govulncheck and OSV match); a module replaced by a folder stays the module, with a note. Without a binary or a Go on the server, `go.mod`, and a warning that says so.
  - **npm**: `package-lock.json`, lockfile 1 (a tree), 2 and 3 (a map) — `pkg:npm/%40scope/name@version`, development packages with `--dev`, links left out, a package nested twice listed once.
  - **wordpress**: WordPress itself (`wp-includes/version.php`, with its CPE — what the NVD matches), the plugins, must-use plugins and themes from their headers; one that Composer installed (Bedrock, wpackagist) is listed once, as the Composer package. Classic, Bedrock and Radicle.
  - **What cannot be listed is said**: a `composer.json` without `composer.lock` or `vendor/`, a `Cargo.toml` without `Cargo.lock`, a `yarn.lock`, `pnpm-lock.yaml` or `bun.lock` (not read).
  - **Formats**: the table (by ecosystem, with versions and licenses), **CycloneDX 1.6** (`metadata.component` is the app — version its short commit, properties `cipi:release`, `cipi:commit`, `cipi:kind`; the repository without the credentials of its URL), **SPDX 2.3** (`SPDXRef-App` DEPENDS_ON each package, DEV_DEPENDENCY_OF with `--dev`), and `--json`, Cipi's summary — what the panel lists.
  - `--output=<file>`, or a folder: `<app>-<release>.cdx.json`. Root only: from the panel API (www-data) the command refuses `--output`, and the document goes to standard output.
  - The API sudoers have `app sbom`: cipi/api 1.57.0 `GET /api/apps/{name}/sbom`, cipi/gui 4.22.0 (an app's **SBOM** section, with the two downloads), cipi/sdk `sbom()`, `cipi-cli apps sbom`. `cipi help app` and the completion have it.
- **`cipi compliance`: NIS2 and CADA.**
  - Every control is mapped to the letters of **NIS2 Article 21(2)** (Art. 23 for incident readiness) and to the sections of the **Annex of Implementing Regulation (EU) 2024/2690**: `report.md` has two more columns, each control its NIS2 line, and a section **NIS2 — Article 21(2) measures** — each letter, its controls on this server and the worst of their results; (a) and (g) are said to be organisational, (f) to be this report run periodically.
  - A section **CADA — Cloud and AI Development Act (proposal)**: COM(2026) 502, presented on 3 June 2026, *not law*; its levels 1 and 2 against what the server shows (data location, SBOM) and what is the provider's (certification, audits, ownership).
  - **`cipi compliance controls --framework=nis2`**: the controls with their NIS2 and IR 2024/2690 mapping; `--json` has `nis2` and `ir2690` for each.
  - **New controls**: `sbom` (the SBOM of every app with a live release, CycloneDX, in the evidence bundle under `evidence/sbom/`), `admin_audit` (Cipi's own log, the panel API's audit trail and root's copy of it, matched by sequence number: a record deleted from the panel's database is a **fail**), `retention` (how long each class of logs is kept; security or admin logs kept less than six months — the Garante's rule on system administrators — is a **fail**), `log_integrity` (the seal: a sealed log changed or removed before its retention is a **fail**), `incident` (a security contact, the authority to notify for an essential or important entity, alerts that reach someone; the 24 h / 72 h / one month of Art. 23 said), `residency` (where the server and its backups are, as declared: in the EU, the EEA, or outside).
  - The header of `report.md` has the profile: organisation, hosting, NIS2 classification.
- **`cipi compliance profile [show|set|unset] [--json]`** (`lib/compliance-admin.sh`): what only the operator knows — `--organisation`, `--provider`, `--country` (ISO 3166, two letters), `--backup-country` (a list), `--nis2=essential|important|none|unknown`, `--contact`, `--authority` (Italy: CSIRT Italia, through the ACN portal). Kept in the vault (`compliance.json`). Cipi cannot tell a country from inside a VPS: declared, not measured, and the report says so.
- **`cipi compliance retention [show|set] [--json]`**: the days each class of logs is kept — `security` (`auth.log`, fail2ban, ufw), `admin` (`/var/log/cipi`: Cipi's actions, its events, the audit trail), `http` (nginx: IP addresses), `apps` (workers, deploys, each app's own logs). `set --security=365 --admin=365 --http=90 --apps=365` writes `rotate` in Cipi's logrotate rules and every app's own (`cipi-home-<app>` takes it at its next rewrite too), and keeps the policy in the vault (`logs.json`). Security and admin: 180 days or more — 30 with `--force`; the others from 7 to 3650. A shorter period deletes the older files at the next rotation, and the command says so.
- **`cipi compliance seal [run|verify] [--json]`** and **`/usr/local/bin/cipi-log-seal`** (`lib/cipi-log-seal.sh`, `/etc/cron.d/cipi-log-seal`, every night at 02:17, after logrotate): each rotated log — `auth.log`, `/var/log/cipi`, fail2ban, ufw, each app's `deploy.log` — gets a record in `/var/log/cipi/log-seal.jsonl` with its SHA-256, size and time, each record carrying the hash of the one before it; the head of the chain goes to syslog (`cipi-log-seal`) at every run. Files are matched by content (logrotate renames `.2.gz` to `.3.gz` every day). `verify` hashes them again: a sealed file changed, or gone before its retention, breaks the seal (exit 1); one gone after its retention is expired, as it should be.
- **`cipi compliance timeline --from=<time> [--to=<time>] [--aware=<time>] [--app=<app>] [--json] [--out=<dir>]`**: one chronology, in UTC, of what the server recorded — SSH logins and failures, sudo and su (`auth.log` and its rotations, the ISO and the traditional format), Cipi's actions and events, fail2ban's bans, the panel API's records, the deploys. `--aware`: when the incident became known — the NIS2 early warning (24 h), the notification (72 h), the final report (one month, never past the end of the next month) and the 72 h of GDPR Art. 33. `--out`: `timeline.md`, `timeline.json` and `SHA256SUMS`, root's. At most 90 days at once.
- **`/var/log/cipi/audit.log`**: rsyslog (`/etc/rsyslog.d/30-cipi-audit.conf`) copies there what the panel API records (`cipi-api`), every deploy (`cipi-deploy`) and the seal (`cipi-log-seal`) — root's, where www-data cannot write. They still go where they always went. A rule rsyslog refuses (`rsyslogd -N1`) is taken out again.
- **`/etc/logrotate.d/cipi-admin-logs`**: `/var/log/cipi/*.log` rotated on its own, kept like the security logs (365 days).
- `cipi help compliance` (also `cipi help nis2`, `cada`, `gdpr`) and the completion have the new commands.

### Changed

- **`/var/log/cipi/*.log` is no longer in `cipi-app-logs`**, with the workers' logs: it has `cipi-admin-logs`, so that `cipi compliance retention set --apps=` never shortens Cipi's own record of what admins did. The days are the same (365).
- **The rule of each app's own logs** (`cipi-home-<app>`) says how long they are kept, and takes the days from `cipi compliance retention` (365 unless set).
- **`compliance.sh` stays read-only**: what writes — the profile, the retention, the seal, a timeline bundle — is in `lib/compliance-admin.sh`.
- `cipi compliance controls` without `--framework` is the ISO 27001 / SOC 2 view, as before; `logging` is titled *Log forwarding*, which is what it checks.

### Notes

- **Migration 5.29.0**: `cipi-log-seal` and its cron; `/var/log/cipi/*.log` out of `cipi-app-logs` into `cipi-admin-logs` — a `cipi-app-logs` edited by hand is left alone, and said; the rsyslog rule, and rsyslog restarted; a first seal of what is on disk. No log is deleted or shortened, no app restarts, nothing is deployed.
- **The evidence bundle has no secrets**, as before: the SBOMs name packages and versions; the audit trail names tokens and addresses — share it with the auditor only.
- **This is evidence, not a certification** — of NIS2 compliance neither: the organisational measures (policies, risk analysis, training, suppliers) are the organisation's. The CADA section describes a proposal.
- **Not run on a real server.** `tests/verify-sbom.sh` (64 checks) builds the SBOM of a Laravel app (installed.json with dev packages, composer.lock of an older release, a lockfile-3 package-lock), a Laravel Rust app (Cargo.lock with a registry and a git crate), a Laravel Go app (a binary built for the test, with a module replaced by a folder; then go.mod), WordPress classic and Bedrock, a custom app and a Node app (lockfile 1), and checks every CycloneDX document against the CycloneDX 1.6 schema (cyclonedx-python-lib, strict) and the SPDX ones with spdx-tools. `tests/verify-5.29.0-compliance.sh` (86 checks) runs the seal over rotated logs (a rotation, a file past its retention, a sealed file edited, a ledger record edited), the retention on logrotate rules in a folder, the profile, the new checks (the panel's database against root's copy, one record deleted), the timeline of a made-up morning (auth.log in both formats, cipi.log, events.log, fail2ban, the panel, a deploy) in Europe/Rome, and the NIS2 and CADA sections of `report.md`. `tests/verify-5.3.1.sh` reads the catalog with its six fields. Every other suite as on 5.28.1.

---

## [5.28.1] — 2026-12-09

**The `deploy.post` steps of `cipi.yml` run on a deploy started by a Git push** ([#611](https://github.com/cipi-sh/cipi/issues/611)). They never had: until 5.7.2 the runner could not read its lib, and since then every step stopped before it started, on `home: unbound variable`. **The lines of `crons:` run in the live release**: `cipi yml apply` wrote them with no folder, and cron ran them from the app's home. Reported by [Redplek](https://github.com/Redplek) in #611, with its cause and its fix; fixed by [Robotcell](https://github.com/Robotcell) in [#612](https://github.com/cipi-sh/cipi/pull/612). **A Laravel Rust or Laravel Go app with `DB_CONNECTION=sqlite` in its `.env` deploys again**: the SQLite guard of 5.26.0 took it for a Laravel app, and stopped on a `database/database.sqlite` it does not have — with its database in `DATABASE_URL`, where Cipi keeps it. **No more daily drop of the RAM cache** ([#615](https://github.com/cipi-sh/cipi/issues/615)): every morning at 05:50 it made nginx, PHP-FPM, MariaDB and Valkey read their files from disk again — suggested by [donniewr](https://github.com/donniewr). **PHP functions can be disabled for one app** ([#617](https://github.com/cipi-sh/cipi/issues/617), also by donniewr): `cipi ini disable add exec,shell_exec --app=shop` writes them in its PHP-FPM pool — from the panel, the API, the SDK and `cipi-cli` too, which add and never take one off.

### Added

- **`cipi ini disable list|add|remove <function>[,<function>…] --app=<app>`** ([#617](https://github.com/cipi-sh/cipi/issues/617)). An app's pool had no `disable_functions` at all, and `cipi ini set disable_functions=…` was refused for "the server-wide hardening", which does not exist: `99-cipi.ini` disables nothing. The list is written in the app's pool as `php_admin_value[disable_functions]` — PHP-FPM adds those functions to what php.ini disables, for that pool alone, and cannot take back one php.ini disables, so it is per app, never server-wide. Web requests only: queue workers, artisan and cron run on PHP's CLI. It is kept in `apps.json` under a key of its own, `disable_functions`: `cipi ini reset --app` drops the overrides and not this, and every rewrite of the pool (an edit, a PHP switch) writes it again. Names are function names (lower-cased, at most 100 per app); one PHP does not know is added, and said. `add` and `remove` restart the PHP-FPM of the app's PHP version, as `cipi ini set --app` does; a Node, Laravel Rust, Laravel Go or Octane app is refused, and so is a pool that is the webhook receiver's alone — what such an app has under `pool.d` is that pool, and it is never written over. `list --json` gives `app`, `php`, `functions` and `suggested` — what the pools of Cipi's webhook receiver disable (`exec,passthru,shell_exec,system,proc_open,popen,pcntl_exec`), offered and never applied.
- **Nothing is disabled unless asked.** `proc_open` alone is Symfony Process and Laravel's Process facade — Browsershot, image optimizers, the sendmail transport, and cipi/agent's anonymizer when the queue is `sync`: a list on every new app would break those with an error 500. Existing apps are as they were; there is no migration.
- **The panel tightens, the server loosens.** The API sudoers have `ini disable list` and `ini disable add` alone; `remove` is the server's shell — the command refuses www-data too. `cipi ini set disable_functions=…` is still refused, and now says where the list is. In the panel (cipi/gui 4.21.0, the Access tab of an app), cipi/api 1.56.0 (`GET|POST /api/apps/{name}/disable-functions`), cipi/sdk (`disableFunctions()->list|add`) and cipi-cli (`apps disable-functions list|add`). `cipi help ini` and the completion have it.

### Fixed

- **Every `deploy.post` step of a webhook deploy failed before it started** ([#611](https://github.com/cipi-sh/cipi/issues/611)):

  ```
  post-deploy [1/1]: artisan inertia:stop-ssr
  /opt/cipi/lib/yml.sh: line 3477: home: unbound variable
  [ERROR]   artisan not found in
  post-deploy FAILED (1): artisan inertia:stop-ssr
  ```

  The folder a step runs in — `~/current`, `~/htdocs` for a custom app — came from `local app="$1" home="/home/${app}" wd="$home"`. Bash expands every word of a `local` before it assigns any of them, so `${app}` and `$home` on that line were the caller's. `cipi deploy` — from a shell, the panel or the API — worked by chance: the function that runs it has a `home` of its own, with the same value. The runner of a push (`cipi-app-post-deploy`) has none, and stopped there under `set -u`. The release was live either way: its steps did not run, and the deploy log said they had failed. #612 gives `app`, `home` and `wd` a `local` each, there and in `_yml_post_deploy_is_custom`, which took its caller's `app` the same way.
- **`cipi yml post-deploy <app>`** stopped the same way.
- **The crontab lines of `crons:`** were written `* * * * * cd  && env … artisan … # cipi-yml` by `cipi yml apply` — run by hand, or after a push with `cipi yml auto` on: with no folder, cron ran them from the app's home, where the release is not, and each run failed into `~/logs/cron.log` (`Could not open input file: artisan`). The apply that follows `cipi deploy` wrote them right, for the reason above, so an app's lines were right or not depending on which of the two applied the file last. They are now `cd /home/<app>/current && …` (`~/htdocs` for a custom app) whichever applies it, and migration 5.28.1 puts right the lines already written.
- **The SQLite guard stopped a Laravel Rust app whose database was in `shared/storage`** — `DATABASE_URL=sqlite:///home/<app>/shared/storage/db.sqlite?mode=rwc`, with a `DB_CONNECTION=sqlite` left in `~/shared/.env`:

  ```
  The SQLite database of this app (DB_DATABASE in ~/shared/.env) is database/database.sqlite, inside the release: every deploy starts from a new checkout, and the next one would start without it. Stopped before anything was built or migrated.
  ```

  `cipi:data_guard` (`lib/deployer/shared.php`) read `DB_CONNECTION` and `DB_DATABASE` for every type, and with no `DB_DATABASE` took Laravel's default — inside the release. They are Laravel's: Laravel Rust and Laravel Go have their database in `DATABASE_URL`, Symfony and WordPress have neither. The guard reads them for the recipes of Laravel and Octane alone (not one that sets `cipi_rust_bin`, `cipi_go_main` or `cipi_docroot`, which only the templates of the other types set); `DATABASE_URL` is checked for every type as before, and stops a Laravel Rust or Laravel Go database inside the release on `DATABASE_URL`. `cipi app status` already told the types apart, and had nothing to say about such an app. The way round of the report — a `DB_DATABASE` in `~/shared/.env` too — can stay, or go.
- **`deployer_shared_ensure_hook`** left a recipe with the hook as it was: it is appended once, and a newer Cipi had no way to put a fix in it. A hook that is not today's is now written again in its place, from its first line (`// cipi:shared-dirs — …`) to its last (`// cipi:shared-dirs end`), the rest of `deploy.php` as it is — by the migration, `cipi app edit --shared-dirs` and `cipi sync`. One with either line missing, or twice, is edited by hand: left alone (rc 1, as for a hand-closed recipe).

### Changed

- **No daily drop of the RAM cache and flush of the swap** ([#615](https://github.com/cipi-sh/cipi/issues/615)). Root's crontab ran at 05:50 `echo 3 > /proc/sys/vm/drop_caches` and, when what was in swap fitted in RAM (5.9.0), `swapoff -a && swapon -a` — with no recorded reason. Linux keeps files in free memory and gives it back as soon as an app needs it: dropping it only made nginx, PHP-FPM, `vendor/`, Valkey and MariaDB read from disk again until the cache filled up, which shows on a VPS with slow disks; the kernel documents `drop_caches` as a tool for testing and debugging. Swap is read back when it is used, the morning flush only did it all at once. `setup.sh` no longer writes the line; the migration takes it out of root's crontab. The swap file and `vm.swappiness=10` are as before; the memory the metrics record (`MemAvailable`) and `cipi status` shows (`free`'s *used*) do not count the cache, so they read the same with it kept.
- **`_node_upstream_ensure`** (`lib/node.sh`, the nginx upstream of a Node SSR app) took its caller's `app` the same way — right until now only because its one caller has an `app` with the same value: one `local` per name there too. `tests/verify-local-same-statement.sh` fails on any `local`, `declare`, `typeset`, `readonly` or `export` in Cipi's scripts that reads a name it assigns itself.

### Notes

- **Migration 5.28.1**: in each app's crontab, the lines of `cipi.yml` (they end with `# cipi-yml`) that read `cd  && ` get the folder `cipi yml apply` gives them now. Nothing else in a crontab is changed; nothing restarts and nothing is deployed. In each app's `deploy.php` that has the hook of the shared directories, the hook is written again with the guard above; one edited by hand is left as it is, and the migration says which, with the command that writes the recipe again. In root's crontab, on a server with apps or without, the 05:50 `drop_caches` line Cipi wrote — 5.9.0's or the one before it — and its comment go; every other line stays, and a `drop_caches` line that is not Cipi's word for word (someone's own, or Cipi's edited) is left as it is, and said.
- **Nothing to change in `cipi.yml`**: the steps of the report run from the next push.
- **Nothing to change in an app's `.env`** for the SQLite guard: its next deploy goes on.
- **Not run on a real server.** `tests/verify-local-same-statement.sh` (30 checks) runs `cipi-app-post-deploy` for real — as root and as the app's user — on a made-up app whose `cipi.yml` has the step of the report; the helpers with nothing of theirs in the caller's scope, and with a caller's `app` and `home` that are not theirs; the crontab lines of `crons:`; migration 5.28.1 on the crontabs of three apps, twice; and the guard above over every script of `lib/`, `scripts/`, `cipi` and `setup.sh`: 24 of them fail on 5.28.0. `tests/verify-5.6.1.sh`, which runs the post-deploy steps the same way, had been failing on `home: unbound variable` too: its post-deploy checks pass again. `tests/verify-sqlite-guard-type.sh` (31 checks) deploys with Deployer 8.0.5 the recipes of Laravel, Laravel Rust, Laravel Go, Symfony and WordPress with the hook — the `.env` of the report, `DB_CONNECTION=sqlite` alone, a database inside the release on each type, which still stops — writes again the hook of 5.26.0 (`tests/fixtures/shared-hook-5.26.0.php`) in a recipe with lines of its own before and after it, twice, and one edited by hand; and runs migration 5.28.1 on six apps, twice: 12 of its checks fail on 5.28.0. `tests/verify-no-drop-caches.sh` (21 checks) reads root's crontab out of `setup.sh` and runs migration 5.28.1 on the crontab of a server installed with 5.28.0 (`tests/fixtures/root-crontab-5.28.0.txt`), with 5.8.0 (`root-crontab-5.8.0.txt`) and with 5.8.0 then migrated by 5.9.0, with apps and without, twice, beside a `drop_caches` line of someone's own, with Cipi's edited by hand, with a `crontab -` that refuses and with no crontab at all: 15 of its checks fail on 5.28.0. `tests/verify-5.9.0.sh` reads the swap line with its memory check from migration 5.9.0, which still writes it, now that `setup.sh` does not. `tests/verify-ini-disable.sh` (36 checks) runs `cipi ini disable` on a server in a folder — list, add, the same again, a name that is not a function, one PHP does not know, more than 100, the pool written again, `cipi ini reset --app`, `cipi ini set disable_functions`, remove from www-data and from the shell, no `--app`, a Node, a Laravel Rust and an Octane app whose webhook receiver's pool stays as it was — and checks the API sudoers with visudo: 25 of its checks fail on 5.28.0. Every other suite as on 5.28.0.

---

## [5.28.0] — 2026-12-08

**`cipi sync export --output` takes the name you give it.** `--output=/root/backups/shop.tar.gz.enc` wrote `shop.tar.gz.enc.tar.gz.enc`; a folder that was not there stopped the export at its very end, with the staging directory — every `.env`, the dumps — left in `/tmp`. The name may end in `.tar.gz.enc`, `.tar.gz` or neither, a folder takes the archive under its usual name, and a path that cannot be written is refused before anything is asked for or staged.

### Fixed

- **`--output=<name>.tar.gz.enc` wrote `<name>.tar.gz.enc.tar.gz.enc`.** The export added `.tar.gz.enc` to whatever it was given but a trailing `.tar.gz`. The archive is now `<name>.tar.gz.enc` whether the name ends in `.tar.gz.enc`, `.tar.gz`, `.enc` or none of them. The nightly archive of the documentation had that name.
- **`--output` in a folder that is not there** made `openssl` fail at the very end, after the databases were dumped and every `.env` staged: `[ERROR] Stopped unexpectedly at sync.sh:… in _sync_export(): … openssl enc … -out "$archive"`, no archive, and the staging directory (`apps.json`, the `.env` files and the dumps, unencrypted) left in `/tmp`. It is said before anything is asked for or staged: `--output: there is no folder /root/backups`. A folder that cannot be written is said the same way.
- **`--output=<folder>`** wrote `<folder>/.tar.gz.enc`, a hidden file. A folder that exists now gets the archive under its usual name: `<folder>/cipi-sync-<host>-<time>.tar.gz.enc`.
- **`--output` with no path** wrote `true.tar.gz.enc` in the folder `cipi` was run from. It says it takes a path.

### Changed

- **`cipi help sync`** names `--output=<file|folder>`, with an example of each.
- **The 5.27.0 entry below**: `--passphrase=` and `--passphrase-stdin` together are refused by `cipi sync export`; `cipi sync list` and `import` read standard input then, as they did.

### Notes

- **`cipi sync push`** gives its export no `--output`: its archive is named as before.
- **No migration**; nothing restarts.
- **Not run on a real server.** `tests/verify-sync-export-output.sh` (17 checks) runs the export for real — tar, openssl — on a made-up app, each `--output` above among them: 13 of them fail on 5.27.0. `tests/verify-sync-passphrase-no-terminal.sh` 33 OK, every other suite as on 5.27.0.

---

## [5.27.0] — 2026-12-08

**WordPress on Radicle, next to Bedrock.** `cipi app create --wordpress --docroot=public`, or *Radicle* in the layout menu: a [Radicle](https://roots.io/radicle/) project from roots.io — served from `public/`, WordPress in `public/wp`, the content in `public/content`, configured by its `.env` — deployed in zero-downtime releases as a classic or a Bedrock app is. Acorn's caches are built in each release before it goes live; its logs and sessions are kept in `shared/`. Brought by [Davide Prevosto](https://github.com/davideprevosto) in #604, reviewed in #607.

**The passphrase of `cipi sync export` comes first** (#605). With nobody to ask for it — a script, a cron, `ssh` without `-t` — the export dumped the databases and staged every `.env`, then stopped at the prompt, with no archive written and the staging directory left in `/tmp`. The passphrase is now settled before anything is touched; without one, the command says what to pass and ends.

**More from Davide**: a PHP change that stopped halfway on an app with no crontab or no `shared/.env` (#602, and the same lines in `cipi sync import --update`, #608), a new release that a process listening on `0.0.0.0` kept off its port (#603), and the report of #605.

### Added

- **Radicle** (`cipi app create --wordpress --docroot=public`, *Radicle (roots.io)* in the layout menu):
  - **`shared/`**: the `.env`, which Radicle reads itself — no `wp-config.php` of Cipi's, as for Bedrock — the uploads in `public/content/uploads`, and Acorn's `storage/logs` and `storage/framework/sessions`. Acorn's caches (`storage/framework/cache`) stay each release's own: they name the release's paths.
  - **Each deploy runs `acorn optimize`** in the new release when it has `vendor/bin/acorn` (`wordpress:acorn`, after the frontend build): configuration, routes and views cached before it goes live. When it caches nothing — WordPress not installed yet, the database out of reach — the deploy warns and goes on: the site works, uncached, and the next deploy tries again.
  - **A release without `public/wp/wp-settings.php`** stops before it goes live, and says what to check: `extra.wordpress-install-dir` in `composer.json`.
  - **The vhost** denies PHP under `/content/uploads`, as under `/wp-content/uploads` and `/app/uploads` — in the vhost of a Radicle app only.
  - **Everywhere a WordPress app is**: WordPress's cron (`public/wp/wp-cron.php`), WP-CLI's `~/.wp-cli/config.yml` (`public/wp`), `cipi app logs` (`public/content/debug.log` and Acorn's `shared/storage/logs`), `cipi scan` (the uploads), `cipi sync` (the uploads and Acorn's storage), `cipi app show` (*WordPress — Radicle*), `cipi help app`. `--shared-dirs` refuses Radicle's own folders: `public/wp`, `public/content` and its `plugins`, `themes`, `mu-plugins`, `app`, `bedrock`, `database`, `resources`, `routes`, `storage`.
  - **`cipi cache <app> object` refuses a Radicle app** as it refuses a Bedrock one, and says where its configuration is (`bedrock/application.php`); `--json` and the panel say "not supported" for it.
- **`--passphrase-stdin` for `cipi sync export` and `cipi sync list`**, as `cipi sync import` takes it: one line on standard input — not in the process list, nor in the line sudo writes to `auth.log`, as `--passphrase=` is. `export` refuses the two together.

### Changed

- **`cipi sync export` asks for the passphrase first** (#605): `--passphrase=…`, `--passphrase-stdin`, or a terminal — before the databases are dumped and the `.env` files staged, no longer after. A passphrase shorter than 8 characters, and two typed ones that differ, are refused before the export too.
- **Scripts: a passphrase piped on standard input is read only with `--passphrase-stdin`** — by `cipi sync export`, `import` and `list`. `printf 'pw\npw\n' | cipi sync export …` answered the prompt before; now it ends with `No terminal to ask for the passphrase: --passphrase=… or --passphrase-stdin`. Pipe one line, with the flag. `cipi sync push` and the panel's transfers (`--auto-passphrase`) are unchanged.

### Fixed

- **`cipi sync export` with nobody to ask for the passphrase** (#605) — a script, a cron, `ssh` without `-t`, `< /dev/null` — ended with `[ERROR] Stopped unexpectedly at sync.sh:626 in _sync_export()` after the dumps: no archive, and the staging directory — `apps.json`, the `.env` files and the dumps, unencrypted — left in `/tmp`. It now ends before anything is staged, with what to pass. `cipi sync import` and `cipi sync list` on an encrypted archive stopped the same way at their prompt, and say it too.
- **`cipi app edit --php` stopped on an app with no `shared/.env` or no crontab** (#602) — a custom app, a WordPress installed on one: `Stopped unexpectedly at common.sh:… in app_as()`, after the PHP-FPM pool, Supervisor, `.bashrc` and `deploy.php` had moved to the new PHP and before `apps.json` did. The site kept answering; the same command run again finished the change. The crontab is rewritten only when the app has one, `shared/.env` only when it exists.
- **`cipi sync import --update` stopped the same way** (#608) on an app whose PHP on the source is not the one it has here: `Stopped unexpectedly at sync.sh:… in _sync_update_app()`, with the apps after it in the archive not imported.
- **The blue/green switch could hand the traffic to another process** (#603) — Node SSR, Laravel Rust, Laravel Go. Before starting a release on the idle slot it looks for a listener on that slot's port, and matched `127.0.0.1`, `*` and `:::` but not `0.0.0.0`, where a process listens on every IPv4 address (SvelteKit's adapter-node by default). That process kept the new release off the port, answered the health check in its place, and nginx was pointed at it while the deploy reported success. `0.0.0.0` counts now; `[::]` alone does not (IPv6 only).
- **The summary of `cipi app create --wordpress` named `https://<domain>/wp-admin/install.php` for a Bedrock app**, a 404 there: Bedrock and Radicle keep WordPress in `/wp`, and the summary names `/wp/wp-admin/install.php` for them.

### Notes

- **Nothing changes for the apps that exist.** No migration: the vhost of a classic or a Bedrock app is written as it was, byte for byte, and Acorn's step does nothing outside a Radicle app.
- **Not run on a real server.** `tests/verify-wordpress-radicle.sh` (45 checks), `tests/verify-sync-passphrase-no-terminal.sh` (33 — the export run for real, tar and openssl, on a made-up app, with and without a terminal; 19 of them fail on 5.26.0), `tests/verify-app-edit-php-missing-files.sh` (36) and `tests/verify-node-switch-port-in-use.sh` (19). Every other suite gives what it gives on 5.26.0, `tests/verify-5.25.0-issues.sh` included — the vhost of each type held to the previous version's, byte for byte.

---

## [5.26.0] — 2026-12-06

**Every app keeps what it writes.** `--shared-dirs` — which [Ben Knowles](https://github.com/bkno) brought to Node apps in #600 — now works for every type deployed in releases: Laravel, Octane, Symfony, WordPress, Laravel Rust and Laravel Go. A folder the app writes to while it runs — `public/uploads`, a VichUploader mapping, the folder of an SQLite file — lives in `shared/` and is linked into every release, so a deploy no longer starts it empty. A deploy that would lose an SQLite database stops before it builds anything, and says where to keep it.

**Octane no longer answers 500 while it restarts.** A deploy restarts the Octane server on the release that went live; nginx now sends what arrives in those seconds to the app's PHP-FPM pool, on the same release.

**Stop, then start.** `--switch=recreate` for Node SSR, Laravel Rust and Laravel Go: the release that is serving stops before the new one starts, for an app that cannot run twice at once.

**`cipi app status`**: the scheduler's last run, the processes beside the app, the size of its databases and of its Valkey, and what is wrong in its `.env`. **`cipi app clone`** takes a custom app — its files and its databases. **The deploy history says the title of each commit.** **`cipi gui export | import`** move the panel to another server with its users, servers and tokens.

### Added

- **`--shared-dirs` for every app deployed in releases** (`cipi app create|edit --shared-dirs=public/uploads,var/data`):
  - **Beyond what the type shares** — `storage/` for Laravel, Laravel Rust and Laravel Go, `var/log` and `var/sessions` for Symfony, the uploads folder for WordPress — kept in `~/shared/<dir>` and linked into every release by Deployer's own `shared_dirs` (`cipi:shared-dirs`, before `deploy:shared`, reading `~/.deployer/shared.json`, which Cipi writes as the app's user).
  - **The first deploy after a folder is added** copies it from the release that is serving into `shared/` — whole, or not at all — so what the app wrote there until then is kept.
  - **Refused, with the reason**: a path outside the repository, `..`, `.git`, `.env`, `.ssh`, `vendor`, `node_modules`, the code itself or what each release builds (`public`, `app`, `src`, `config`, `public/build`… — a folder inside it is fine), a folder that overlaps what the type shares or another one of the list, more than 10. Not for a custom app: its folder is the app.
  - **`--shared-dirs=none`** goes back to what the type shares. A folder taken off the list keeps its files in `shared/`; new releases do not link it. Every change takes effect on the next deploy.
  - **Laravel Rust and Laravel Go** take it too, for a disk outside `storage/` (they serve the `public` disk from `storage/app/public` at `/storage` themselves: no `public/storage` link to make).
  - **Everywhere an app is carried**: `cipi app show` (*Shared dirs*), `cipi app clone`, the preview of a branch (the same folders, empty), `cipi sync` (their files travel with the app), and `cipi.yml` — `deploy.shared_dirs: [public/uploads]` for these types, `node.shared_dirs` for a Node app as before.
- **The SQLite guard** (`cipi:data_guard`, after `deploy:shared`): a deploy whose SQLite database is inside the release — `DB_CONNECTION=sqlite` with `DB_DATABASE` empty (`database/database.sqlite`) or pointing into a release, a `DATABASE_URL` of Laravel Rust, Laravel Go or Symfony (`sqlite:///%kernel.project_dir%/var/data.db`) outside what is shared — stops before anything is built or migrated: the next release would have started without it. The message says where to keep it for the type (`DB_DATABASE=/home/<app>/shared/storage/…`, `DATABASE_URL=sqlite://storage/…?mode=rwc`, `sqlite:storage/…`, `--shared-dirs=var/data`) and, when the release that is serving has the file, to copy it there first. A database file that comes with the repository is the repository's: the deploy goes on and says so. In memory: nothing to keep.
- **`--switch=bluegreen|recreate`** (`cipi app create|edit`), for an app with a server of its own — Node SSR, Laravel Rust, Laravel Go. `recreate` stops the release that is serving, and what runs beside it (the queue worker, Reverb, SSR), before the new one starts — for an app that holds what only one process may hold: an SQLite file in exclusive mode, a lock, a connection to a device, a session an outside service allows only once. nginx answers 502 until the new release answers on its health path; if it never does, it is stopped and the previous release is started again. `bluegreen` stays the default. `cipi app show` and `cipi node status` say it.
- **`cipi app status <app> [--json]`** — what the HTTP check cannot see, measured on request:
  - **The scheduler**: every `schedule:run` line Cipi writes in a crontab now records when it ended and its exit code (`~/logs/.schedule-last`); the state is `ok`, `late` (no run for longer than it should), `failing` (the last run ended with an error), `waiting`, `off`, or `n/a` for a type that has none.
  - **The processes**: each program of the app's Supervisor files — queue workers, Horizon, Reverb, Octane, the blue/green slots, SSR — with its role and state.
  - **The databases** (size and tables) and **the Valkey** of the app (memory used of its limit, keys; one that does not answer).
  - **Checks**, `crit`, `warn` or `info`: `APP_KEY` empty, `APP_DEBUG` on in production, `APP_ENV` or `LOG_LEVEL=debug` that do not fit production, `APP_URL` on another domain or on `http://` with a certificate, mail written to the log, a driver on Redis with no Valkey, a queue with no worker, Horizon installed and not running the queues or on and not running, a scheduled app with the scheduler off, a program in `FATAL`, Symfony's `APP_ENV`/`APP_DEBUG`/`APP_SECRET`, a Messenger transport with no worker, `WP_DEBUG` in production — and an SQLite database inside the release, before a deploy stops on it.
  - From the panel: `www-data` may run `cipi app status *`.
- **`cipi app clone <app>` takes a custom app**: a custom app of its own on the clone's domain with the same PHP, document root and PHP entry list, a copy of `htdocs` (read as the source's user, written as the clone's), and for each linked database one of its own — with the data unless `--no-db`. The clone's database user is given the source's password (its hash, for MariaDB and PostgreSQL), and the lines of the copied files that name the database and its user (`wp-config.php`, an `.env`, a DSN) are pointed at the clone's: the copy never writes into the source's data. What still names the source's database is listed. A WordPress copy answers on the clone's domain once wp-cli is on the server (`wp search-replace`); otherwise the command to run is shown. A Laravel app is cloned as before, with its shared directories; Node, Laravel Rust, Laravel Go, WordPress and Symfony apps are copied as the preview of a branch (`cipi preview create <app> <branch> --db=copy`), and the command says so.
- **The commit of each deploy, and its title**: `cipi deploy --history <app>` has a COMMIT column — the commit of each release that went live, from the deploy ledger, and its title, read from the app's clone of the repository — and `--json` (and `cipi deploy --last --json`) carry `commit` and `subject`.
- **`cipi gui export [--output=FILE]`** and **`cipi gui import FILE [--yes]`** — the panel moves to another server with everything it knows: its users with their 2FA and passkeys, the servers it manages and their API tokens, teams, connectors, notifications. The archive holds the panel's database as SQL, the `APP_KEY` that decrypts what is in it and the single sign-on settings, encrypted with a passphrase (`--passphrase-stdin`, or asked). The import goes on a server where the panel is installed already (`cipi gui <domain>`): its own database and key are kept aside, replaced and migrated. The servers it lists keep their addresses: an API that admits clients by address has to admit the new one.

### Fixed

- **A deploy of an app with no HTTP healthcheck ended with `[ERROR] Stopped unexpectedly at health.sh:299 (exit 2)`** in its log after a successful deploy: the post-deploy step returned its status — 2, "no healthcheck set" — through the error trap instead of exiting with it.
- **Octane answered 500 (and 502) during a zero-downtime deploy.** A FrankenPHP server serves the release it was started from, so a deploy restarts it on the new one; in the seconds that took, nginx had nothing to send requests to, and the `octane:reload` that followed reloaded a server that was still starting. The vhost of an Octane app now proxies to an upstream with Octane first and the app's PHP-FPM pool as its backup, on the same release: a request that never reached Octane is answered by PHP-FPM, one that did is never sent twice. The reload after the restart is gone from the recipe.

### Changed

- The migration writes the vhost of every Octane app again (each one is put back if `nginx -t` refuses them), adds `cipi:shared-dirs` and the SQLite guard to the recipes of every app deployed in releases — nothing is shared that was not until a list is set — adds the heartbeat to every `schedule:run` line, and adds `app status` to the panel's sudoers. Nothing is restarted or deployed.

---

## [5.25.0] — 2026-12-04

**Laravel Go, compiled on the server and switched blue/green.** `cipi app create --go`: the app Laravel for Go compiles to — one binary that serves HTTP itself — built with `go build` at every deploy, started beside the release that is serving and given the traffic only once it answers on `/up`. The second app of that kind after Laravel Rust, on the same blue/green slots. Experimental, as the framework is in beta.

**A Go for the server.** `cipi go`: the latest stable Go from go.dev in `/opt/cipi/go`, checked against the sha256 go.dev publishes for it. A `go.mod` that asks for a newer one is followed by the go command itself, in the app's own cache.

**A certificate of your own, next to Let's Encrypt.** `cipi ssl custom <app> --cert= --key=`: one bought from a CA, issued by a company's CA or made by hand is served instead of the Let's Encrypt one — for an app, and with `cipi api ssl` / `cipi gui ssl --cert= --key=` for the panels. Checked before it is installed, never renewed, removed with one command.

**The installer asks how far to harden SSH, and works on a private network.** High — what Cipi has always done — unless `low` is chosen: nothing else leads there. The server's address falls back to the one of its own interface where no public one is found, and can be said.

**Basic auth in front of the panel** (#597): `cipi gui basicauth enable` — a user name and a password the browser asks for before the panel's own sign-in page.

**Three issues**: `cipi scan paths` and the PHP files that appear among uploads (#586), `cipi nginx real-ip lock` (#587), `cipi php entry` (#588).

### Added

- **`cipi app create --go`** (or `--framework=laravel-go`, or *Laravel Go* in the menu):
  - **Releases from Git**: the commit in `releases/<n>`, the frontend build when the repository has a `package.json` (`npm ci`, then `--build`, `npm run build` unless told otherwise), `go build -o bin/app .` — the module cache and the build cache kept between releases in `~/.cache/cipi-go`, outside the releases and outside `shared/` — `bin/app migrate --force` (`cipi app deploy-config <app> --no-migrate` turns it off), then the release is started on the idle slot and has to answer on `/up` before nginx moves and `current` follows. A deploy that fails leaves the release that was serving where it was; `cipi deploy <app> --rollback` switches back to the binary of the release before.
  - **`shared/`**: the `.env` — `APP_KEY`, `APP_URL`, `APP_ENV=production`, `APP_DEBUG=false`, `DATABASE_URL`, sessions, cache and queue in the database (cookie, memory and sync with `--no-db`), logs to stderr, which is the slot's log — and `storage/` as Laravel's skeleton has it: the two disks, the file sessions, the daily logs. `SERVER_HOST` and `SERVER_PORT` are the slot's, set by Cipi for each process.
  - **A database** named after the app (`--db=NAME` for another name, `--no-db` for none), on PostgreSQL where the server has it and on the server's default where it has not (`--engine=mariadb|pgsql` says otherwise): the driver is Go code of the app — `Options.Drivers` in `bootstrap/app.go` — and Laravel's skeleton lists `postgres.Driver` alone.
  - **The driver of the server's database is in the build** (`go:driver`, after `go:config`): the go command is asked which packages the binary is built from (`go list -deps`). Where the `DATABASE_URL`'s driver is not among them and another of Laravel's is — the skeleton lists `postgres.Driver` alone, and the server has MariaDB — Cipi adds it to **this release's copy** of `bootstrap/app.go`: the import of `go.laravel.com/db/<driver>`, marked as Cipi's, and the driver in `Options.Drivers`; the build then runs with `-mod=mod`, so the go command takes the package from the go.laravel.com the app already requires. The repository is not touched, the deploy says which two lines make it the repository's own, and until then each deploy does the same. Where it cannot be done — no single `Drivers: []db.Driver{` to add to, a module the go command cannot get — the file is put back and the deploy stops before the build, with go's own words and the lines to write. An app with none of Laravel's drivers (it may have one of its own) gets a warning; one that is not built on Laravel's database package, nothing.
  - **The queue worker and the scheduler**, on by default as a Laravel app has them (`--no-queue`, `--no-scheduler`; later `cipi app edit <app> --queue=on|off --scheduler=on|off`): `bin/app queue:work` as a Supervisor program beside the two slots (`<app>-queue`), restarted on the release that went live once nginx has moved, with two and a half minutes to finish its job on `SIGTERM`; `bin/app schedule:run` every minute from the app's crontab, and `schedule:interrupt` after a deploy.
  - **Inertia SSR** (`--ssr`, `cipi app edit <app> --ssr=on|off`), **on a port of the app's own**: `node bootstrap/ssr/app.js` beside the app (`<app>-ssr`), on localhost, on a port between 13800 and 13899 kept in `apps.json` (`go_ssr_port`). The bundle the frontend build writes listens on Inertia's 13714 whatever the app, so the program is started with a preload of Cipi's (`/usr/local/share/cipi/ssr-port.cjs`) that makes its server listen on the app's port instead, and `INERTIA_SSR_URL` in the `.env` tells the app where it is — so any number of Laravel Go apps of a server can have SSR. The frontend build becomes `npm run build:ssr`. With the SSR server down, Inertia renders in the browser.
  - **`--go-main=<package>`** (and `cipi app edit <app> --go-main=`): the main package when it is not the repository's root — `./cmd/server` — for the build and for the driver. `.` unless given; a package that is not there, or is not `main`, is the deploy's error, by name.
  - **Reverb** (`cipi app reverb enable <app>`): the binary's own `reverb:start` beside the slots, on a localhost port, with nginx sending the Pusher paths to it. Every Laravel Go binary has the command: nothing to add to the build.
  - **The rest of an app**: Cipi's Git webhook (no cipi/agent), `cipi app artisan <app> <command>` and `laravel <command>` in the app's own shell for the commands of the binary, `cipi app logs <app> --type=go` (the process's output and `storage/logs`), `cipi app run --commands`, `cipi app show` and `cipi app list` (runtime `go`), `cipi app deploy-config` (`framework: "laravel-go"` in its JSON), `cipi node status|restart|logs`, previews of a branch (`cipi preview`), `cipi sync`, and the `node:` section of `cipi.yml` (version, build, health_path).
- **`cipi go`** (lib/go.sh) — `status [--json]`, `install`, `update`, `remove`, `clean <app>`.
  - **`install`** (it comes with the first `--go` app): the latest stable of `https://go.dev/dl/?mode=json` — the highest version of the list, a release candidate is not one — its `linux-amd64` or `linux-arm64` archive downloaded over https, checked against the sha256 of the list and unpacked into `/opt/cipi/go/<version>`; `/opt/cipi/go/bin` points at it. Root's, read and run by the apps.
  - **`update`**: the latest stable beside the one in use, then `bin` moves in one step. Apps keep running the binary they have and are rebuilt by their next deploy; the Go that was in use stays on disk until the update after — a build that is running finishes with it.
  - **`remove`** is refused while a Laravel Go app is there. **`clean <app>`** removes the app's module cache and build cache, as the app (the next deploy downloads and compiles from the start).
  - **A `go.mod` that asks for a newer Go than the server's, or names a toolchain, is followed**: the go command downloads that toolchain itself (`GOTOOLCHAIN=auto`), verified against Go's checksum database, into the module cache of that app. No helper of root's, and nothing another app sees. The deploy says which Go built the release.
- **The panel** (`www-data` sudoers): `go status --json`, `go install`, `go update`, `go clean <app>`.
- **`cipi help go`**, the commands in `cipi help`, completion for `cipi go` and `--go`.
- **`cipi ssl custom <app>`** (lib/custom-cert.sh) — `--cert=<file> --key=<file> [--chain=<file>]`, `--pem-stdin`, `--remove`, and with nothing, or `--json`, what is installed.
  - **Checked before anything changes**: PEM, one key without a passphrase, the key is the certificate's, the dates, and the certificate is valid for the app's primary domain. Told, and done anyway: an alias it does not cover, an expiry within 30 days, a certificate that came without its chain.
  - **Served instead of Let's Encrypt's**, from `/etc/ssl/cipi-custom/<app>/` (root's): the vhost takes the certificate of your own first, then a Cloudflare Origin CA one, then Let's Encrypt's. A certificate nginx refuses is not installed, and what was served before — the previous one of your own, Let's Encrypt's, plain HTTP — is back.
  - **The Let's Encrypt certificate stays** on the server and keeps renewing: `--remove` goes back to it, or says that the app answers on `http://` only. `cipi ssl install` on an app served with its own is refused unless `--replace-custom`: yours keeps serving until Let's Encrypt's is issued.
  - **Nothing renews it.** `cipi ssl status` shows it with its date, and `cipi monitor`'s certificate check reads it as it reads the others.
  - **From the panel** the certificate and the key come on standard input (`--pem-stdin`), never as a path of the server; `www-data` may run `cipi ssl custom *`.
  - Deleting the app removes it. A change of domain keeps it and says whether it is valid for the new name. `cipi sync` does not carry it: the import says which apps had one. `cipi zt`'s Origin CA certificate is not installed over it.
- **`cipi api ssl` and `cipi gui ssl` take `--cert= --key= [--chain=]`, `--pem-stdin` and `--replace-custom`** — and `cipi api <domain>`, `cipi gui <domain>` and their `move` take the first three at setup. Checked as an app's is; the panel's vhost is as it was if nginx refuses. A move to a name the certificate is not valid for removes it and asks Let's Encrypt; one to a name it still covers (a wildcard) keeps it. Without a certificate of your own, the two commands are what they were.
- **The installer asks the SSH hardening level** (`SSH_HARDENING=high|low`, or the question: Enter, no terminal, anything but an explicit `low` is **high**).
  - **High** is what Cipi has always written, byte for byte: the `cipi` user alone, with a key, no root login, no passwords.
  - **Low** leaves who may log in, and how, as the image has it — root, passwords, other users — and adds what Cipi needs; a key for `cipi` is optional. An `AllowUsers` or `AllowGroups` of the image is kept, and the installer says what that leaves out.
  - **`cipi ssh hardening`**: the level, and what `sshd` actually applies (`--json`). **`cipi ssh hardening high`** raises a server installed low: it needs a key for `cipi`, works on a copy that `sshd -t` accepts and `sshd -T` shows effective, keeps a backup, reloads. No command lowers it.
  - `cipi credentials` and the compliance report say the level.
- **The server's address, on a private network too.** The installer asks three services for the public address instead of one, takes only an answer that is an IPv4 address, and falls back to the address of the interface the default route leaves from: a VPS in a VPC with no public address installs. Behind NAT both are shown. `SERVER_IP=<address>` says it at install; **`cipi server ip`** shows the public, the internal and the declared one (`--json`), **`cipi server ip <address>`** declares it, **`auto`** forgets it. Every place that asked one service — the summaries, `cipi ssh`, `cipi sync`, the API's and the metrics' status, the panels' DNS check — asks this.
- **`cipi scan paths <app>`** (#586) — `--uploads=a,b` names the folders of a site where files arrive (`uploads`, `images/products`), `--exclude=c,d` what the integrity check leaves out (`cache`), `none` empties either, `--json`. Kept in `apps.json`, not in `cipi.yml`: a file in the app's tree can be written by what the scan is there to catch. The folders Cipi already knew (`wp-content/uploads`, `storage/app`) are scanned as before.
  - **A PHP file that appears in an upload folder, or changes there, is reported** by name by the nightly scan, in a section of its own and in the notification, until it goes or is accepted (`cipi scan manifest <app>`). The ones there when a folder is first watched are accepted as they are, and listed once.
  - **An app with no manifest gets one at its first scan**, with a notification, instead of being skipped every night.
- **`cipi nginx real-ip lock`** (#587) — `[--yes] [--force]`: 80/443 from Cloudflare's ranges only, in UFW, written again every night with the ranges — nobody goes around the proxy with a `CF-Connecting-IP` of their choice. Refused, with the names, while a certificate still renews over HTTP-01 or a name does not go through Cloudflare (`--force` goes ahead), under Zero Trust (its own lock is `cipi zt lock http`), with real-ip off, with UFW inactive. **`unlock`** opens them; `real-ip off` is refused while locked; `status --json` says `locked` and `lock_by`. `www-data` may run `lock --yes` and `unlock`.
- **`cipi php entry <app>`** (#588) — the `.php` files of an app that PHP runs: `index.php,admin/tool.php` (ten at most), `off` for every `.php` as before, `--json`. With a list, any other `.php` is a 404 from nginx: a file dropped among uploads is not executed. **New Laravel apps on PHP-FPM are created with `index.php`** (`--php-entry=<list>|off` says otherwise; a clone and a preview take their source's). Existing apps, and every other type, keep the vhost they have until the command is run. A vhost nginx refuses is put back.
- **`cipi gui basicauth enable|status|disable`** (#597) — HTTP basic auth (RFC 7617) on the whole panel, for a server whose panel is not behind Cloudflare Access (`cipi zt access enable --gui` is the stronger one, and stays).
  - **`enable [--user=NAME] [--password=PASS]`**: `admin` and a generated password, shown once, when not given (a terminal asks). Run again with another `--user=` to add a user; the same name replaces its password. The credentials are an apr1 htpasswd file, `/etc/nginx/cipi-basicauth/gui.htpasswd` (root:www-data, 640), in the directory the apps' basic auth uses — `gui` is a reserved name, no app can have that file.
  - **In the vhost, between two marker comments**, in the server block that has the panel's root: `auth_basic` and the file, and the ACME challenge path (`/.well-known/acme-challenge/`) left open so the certificate keeps renewing. Put in — and taken out — in the vhost as it is, after certbot has rewritten it: what certbot wrote is untouched, the redirect block has none.
  - **Nothing half-done**: `nginx -t` must accept it; if it does not, the vhost, the credentials and the flag are as they were. A flag without credentials is not on, so nobody is locked out by a missing file.
  - **`cipi gui move` keeps it**: the vhost written again for the new domain has the block. **`disable`** takes the block, the file and the flag away and leaves the vhost as it was before; `cipi gui remove` takes the file with it. `cipi gui status` says when it is on.
  - Logged, and notified (`gui_basicauth`, Security). Not a command of the panel's own sudoers: a panel does not decide who may reach it.

### Changed

- **`cipi-node-switch` and `cipi-node-run` know the two frameworks by name** (`laravel-rust`, `laravel-go` in the state file): the same slots, the same programs beside them, `SERVER_HOST` and `SERVER_PORT` for the slot. A Laravel Rust app's programs are written as they were; only a Laravel Go worker gets the longer stop.
- **Messages that named Laravel Rust alone name the two** where the two are meant: `--queue`, `--scheduler` and `--ssr` on an app of another type, `--no-queue` on create, Reverb on a custom app. `--rust-bin` is still a Laravel Rust app's, and is refused on a Laravel Go app (its binary is the main package of the repository).

### Fixed

- **`cipi scan` looked for an app's upload folders under another app's home** where the calling function had a variable named `app` (`local app="$1" home="/home/${app}"` reads `${app}` before it is set), **and found no PHP file through the `current` link of an app in releases** (`find -P` does not follow it). Both in the nightly scan.

### Notes

- **Nothing changes on a server without Laravel Go apps.** No migration: an update brings `lib/go.sh`, the recipe, the switch and the launcher, and writes the panel's sudoers again. Go is installed with the first `--go` app, not before.
- **nginx is in front of the app**, on the same server: `m.Proxies = []string{"127.0.0.1"}` in `bootstrap/app.go`, for `https://` URLs and the visitor's address. It is a line of the repository — the summary of `cipi app create --go` and `cipi help go` say so.
- **A Laravel Rust app's Inertia SSR is what it was**: one app of the server, on 13714 (`lib/rust.sh` is unchanged). A Laravel Go app neither takes that place nor is refused by it.
- **The Go an app runs on**: a `go.mod` that asks for a newer Go is followed by the go command itself (`GOTOOLCHAIN=auto`), with no helper of root's — and `cipi go status` says, for each app, the Go its binary was built with.
- **The queue worker of a Laravel Go app is given 150 seconds to stop**; a Laravel Rust one 60, as before.
- **In `apps.json`** a Laravel Go app is what a Laravel Rust app is — `custom: true`, `runtime: "node"`, `node_mode: "ssr"` — with `node_framework: "laravel-go"` and `go_queue`, `go_scheduler`, `go_ssr`. What is the same for the two is asked of the kind (`app_binary_kind`, lib/common.sh).
- **The API, the panel, the SDK and the CLI client follow** — cipi/api 1.54.0, cipi/gui 4.18.0, the PHP SDK and `cipi-cli` — with Laravel Go apps (create and edit, `go_main`, the server's Go and the Go each app runs on) and the certificate of your own for an app, and the documentation site has the pages of this release. The SSH level, the server's address, `cipi scan paths`, `cipi php entry` and the real-ip lock are commands of the server, with no route.
- **Not run on a real server.** Four suites, 573 checks. `tests/verify-5.25.0.sh` (234) runs the recipe's tasks for real with this machine's go — `go:config`, `go:driver` adding a driver against a module that stands in for `go.laravel.com`'s database packages, `go build` with and without `--go-main`, `migrate`, the binary started by the launcher on a slot's port, the SSR preload under a real `node` — the toolchain over a mirror for curl, and the blue/green switch over stubs. `verify-5.25.0-server.sh` (111) runs the installer's questions and `setup_ssh` on a copy of `sshd_config` — the high level compared byte for byte with what the installer of 5.24 writes — the address with every service down, and `cipi ssh hardening` with `sshd` stubbed. `verify-5.25.0-ssl.sh` (120) installs, replaces and removes certificates made with a real `openssl` CA, with `nginx` and `certbot` stubbed. `verify-5.25.0-issues.sh` (108) compares the vhost of every type of app with the one 5.24 writes, and runs the scan on real trees. The earlier suites give what they give on 5.24 (one of them counted two SSL install paths: there are three now). Not run: a real `sshd`, `nginx`, `ufw`, `certbot` or ClamAV. Laravel's own skeleton (laravel/go, 0.x) was taken as far as its frontend goes — `npm run build:ssr`, the SSR server answering — and the framework's source (go.laravel.com v0.2.0) was read for what the recipe relies on; its Go build needs Go 1.27 and go.laravel.com's modules, and the machine this was written on reaches neither go.dev nor Go's module proxy. `cipi app create --go` end to end is read from the source and run step by step.

---

## [5.24.0] — 2026-12-02

**A domain for the server itself.** A wildcard record that points at the server — `*.example.com`, or a level down, `*.cipi.example.com` — with no app on it: `cipi server domain set '*.example.com'`. Cipi makes names under it for what belongs to the server and not to one app's domain.

**cipi/agent is optional.** With a server domain the Git webhook of every app is `https://webhooks.<domain>/<app>`, answered by Cipi itself: a Laravel app deploys on push without the agent in its project. Where the agent is, its own webhook comes first.

**Previews of a branch.** `cipi preview create <app> <branch>` (or `cipi app feature-branch <app> <branch>`): a copy of the app on another branch, on `<app>-<branch>-<random>.<domain>`, with a database and a certificate of its own — removed when the branch is deleted from the repository.

**Each type of app runs and logs what is its own.** `cipi app run` takes WP-CLI and Symfony's console and suggests commands per type; `cipi app logs` follows Laravel's log for a Laravel app, Symfony's for a Symfony one, WordPress's, a Node process's.

### Added

- **`cipi server domain`** (lib/server-domain.sh) — `set <*.example.com> [--no-ssl] [--skip-dns-check]`, `remove [--yes]`, `status [--json]`, `sync`.
  - The record is checked before anything is written: `webhooks.<domain>` has to reach this server, and a name nobody made has to resolve too — a record for one name is not a wildcard, and previews need any name.
  - Saved in `server.json` as its base (`server_domain`), next to what is there. The installer asks for it (optional), after the Git token; `cipi api` without a domain suggests `api.<domain>` — asked at a terminal, taken where there is nobody to ask.
  - `remove` is refused while previews live under the domain.
- **The webhook on the server's domain.** One vhost (`cipi-webhooks`), one certificate, one location per app in `/etc/nginx/cipi-webhooks/<app>.conf`: `POST /<app>` goes to Cipi's receiver in that app's own PHP-FPM pool. It runs as the app user, verifies the provider's signature and drops `~/.deploy-trigger`, as on the app's domain — nothing new can be done through it.
  - A Laravel app's pool may read the receiver (`open_basedir`; pools already written get the folder when the domain is set). An Octane app has no pool of its own: it gets one for the receiver alone — on demand, two children, no `exec`.
  - **Where the agent is, the agent comes first** (`app_webhook_url`, lib/common.sh — the one place that decides): a Laravel app whose live release has `vendor/cipi/agent` keeps `https://<its domain>/cipi/webhook`. Otherwise the server's domain when there is one, otherwise the app's own, as before.
  - **The provider's webhook follows** (`webhook_reconcile`): when the domain is set or removed, at `cipi git refresh`, and after a `cipi deploy` that brought the agent in or took it out. A webhook Cipi registered is moved; one made by hand is named with its new URL. What was registered is recorded (`webhook_url`).
- **`cipi app webhook show <app> [--json]`** — where a push goes, who answers it, the secret, whether it deploys, what the provider has, and what is still missing (the agent, a certificate). `cipi deploy <app> --webhook` says the same.
- **`cipi app webhook auto <app> on|off`** — a push deploys by itself (the default), or is ignored. Cipi's receiver answers `202` without queueing; a push that reaches cipi/agent is held by the deploy wrapper, which reads the same switch (`auto` in `~/.cipi/webhook.json`). What is not a push — `cipi deploy`, the panel, the agent's MCP deploy tool — still deploys.
- **`cipi app webhook rotate <app>`** — a new secret for every type of app, with or without a provider token: written where each receiver reads it, registered on the provider when Cipi can, and otherwise said with the URL it belongs to. (`recreate --rotate-secret` needs a token, as before.)
- **A public repository that is not yours**: `cipi app create … --public`, `cipi app edit <app> [--repository=] --public` (`--no-public` to take the mark off). Read over `https`, checked before anything is created (it has to be readable by anybody: asked as `nobody`, with no key, no saved credentials and no prompt). No deploy key and no webhook are asked of the provider — nobody but the owner can add a webhook — and the summary, `cipi app show` and `cipi app webhook show` say that deploys are by hand.
  - Found out without the flag too: a repository the saved token could put no key on, and that anybody can read, is read over `https` from then on — its first deploy failed at the key — and marked.
- **`cipi preview`** (lib/preview.sh) — `create <app> <branch> [--db=empty|copy|none] [--no-deploy] [--no-ssl] [--keep]`, `list [app] [--json]`, `keep <preview> on|off`, `delete <preview>` (or `<app> <branch>`) `[--yes]`, `sweep`. `cipi app feature-branch <app> <branch>` is the same command (`--delete` removes).
  - A preview is an app of its own, made like the one it comes from — type, PHP, repository, build, engine — for Laravel (FPM and Octane), WordPress, Symfony, Node and Laravel Rust apps. Its host is `<app>-<branch>-<random>.<domain>`; its name — the Linux user, and the database — is the same three parts without what neither can have in a name (`shop-new-cart-7asfy.example.com` → `shopnewcart7asfy`).
  - The `.env` is the app's, without what is the app's own: keys and salts, database, URLs, Valkey, Reverb, search. `--db=copy` fills the database with the app's.
  - **cipi.yml**: a preview's environment is `preview`, so a `cipi-preview.yml` in the repository is read before `cipi.yml`; it is applied after each deploy when the app has that on.
  - It gets its certificate and its first deploy at once; a push to the branch deploys it (its own webhook, on the server's domain).
  - **It goes when the branch goes.** The preview's receiver notes the deletion; `cipi preview sweep` — every five minutes, `/etc/cron.d/cipi-preview`, written when the domain is set — asks the repository itself and removes the preview only when the repository answers and has no such branch. A preview without a webhook is asked about every half hour. The database made with it is dropped with it (an app keeps its linked databases; a preview takes its own).
- **`cipi app run`**: `wp` (WP-CLI, `cipi package install wp-cli`; no `shell`, `edit`, `--prompt`, `db cli`) and Symfony's console as `php bin/console …`. `cipi app run --commands <app> [--json]` lists what is worth running in that app — WP-CLI for WordPress, the console for Symfony, npm for Node, Composer and npm for Laravel. Each suggestion is written for where it runs — the live release for everything deployed in releases (an archive: no `.git`, and nothing of the home above it), `htdocs` for a custom app.
- **`cipi app logs <app> --type=app`** — the application's own log, whatever the app is: Laravel's `storage/logs`, Symfony's `var/log`, WordPress's `debug.log` (of the live release; Bedrock's `web/app`) and `~/logs/wordpress*.log`, a Node app's process, a Laravel Rust app's process and `storage/logs`. Each is also a type by its name (`laravel`, `symfony`, `wordpress`, `node`, `rust`); `--types [--json]` lists the ones an app has. `all` reads the app's own log with the server's.
  - A new WordPress app can name the file of its debug log (`WP_DEBUG_LOG=/home/<app>/logs/wordpress.log`), so it outlives a deploy.
- **The panel** (`www-data` sudoers): `server domain status|set|remove|sync`, `app webhook show|auto|rotate`, `preview list|create|keep|delete`. `apps-public.json` says `preview_of`, `git_public` and `webhook_auto`.

### Fixed

- **`cipi app run <app> …` on a WordPress or Symfony app ran in `~`**, where `composer install` and `php bin/console` found nothing: it runs in the live release, as for a Laravel app.
- **`php` in `cipi app run` was the server's PHP**: it is the app's, as in the app's own shell — `php bin/console` of an app on 8.4 no longer runs on 8.6.
- **`cipi git refresh` and `cipi git check` left out the webhook of a WordPress or Symfony app** (they asked whether the app was Laravel or Node, not whether it had a webhook), and `cipi git refresh --rotate-secret` wrote a Node app's new secret to an `.env` its receiver does not read.
- **A push that deleted the app's branch queued a deploy** of a commit that was not there (`fatal: not a valid object name`): it is acknowledged and ignored.
- **`cipi app logs <app> --type=laravel` is still the app's own log on an app that is not Laravel** — it was the name that log had before each kind got one, and it is what a panel or a script that was not updated asks for: a Symfony app answers with `var/log`, as it did; a WordPress or a Node app with its own log, where it got the whole of `~/logs`. Only the new names are strict: `--type=symfony` on a WordPress site is refused, with the types the app has.

### Notes

- **Nothing changes on a server without a domain of its own**: webhooks are where they were, a Laravel app still needs cipi/agent for them, and `cipi preview` says what it needs. No migration.
- **Existing webhooks keep working when the domain is set**: the location on the app's own domain stays (Node, WordPress, Symfony), and a webhook Cipi registered is moved to the new URL then and there. One made by hand keeps its old URL until it is changed — `cipi app webhook show <app>` names both.
- **A preview has a deploy key of its own**, registered by the saved provider token like any app's. It does not share the app's: that key also opens the app's own user to Deployer, and a branch under review is not the place for it. Without a token the key is added by hand before the first deploy (the summary says so), or the repository is public.
- **Behind Cloudflare's tunnel or a mesh lock** (`cipi zt`) ports 80 and 443 are closed to the world: `webhooks.<domain>` and the previews have to be published the way the apps are. Not done by this release.
- **cipi/agent** still gives what it gave — health, MCP, the anonymizer — and its webhook. It reads the `auto` switch itself from its next version; on the ones before, the deploy wrapper holds the push.
- **Not run on a real server.** `tests/verify-5.24.0.sh` (186 checks) runs the receiver for real under `php -S` (auto off, a deleted branch for GitHub, GitLab, Bitbucket and Azure DevOps, a preview), the deploy wrapper over trigger files, the sweep and the public check against repositories made with this machine's git, and the endpoint (vhost, locations, pools) in a folder of its own. `cipi server domain set` end to end — certbot, nginx, a real DNS — and `cipi preview create` past `cipi app create` are not: their order is read from the source and their steps run one by one. `tests/verify-5.23.0.sh` follows the Laravel pool to its new `open_basedir`.

---

## [5.23.3] — 2026-12-02

**A Laravel Rust app builds with the driver of its database.** The driver is compiled into the binary — a Cargo feature of `laravel-rust` — and Laravel's skeleton names PostgreSQL's alone. On a MariaDB database the deploy stopped before the build and asked for a commit to a repository that is often not the app's to change. The deploy now gives the build the driver it lacks: `cargo build --release --features laravel-rust/database-mysql`.

**A deploy that fails is no longer reported as a bug of Cipi's**: `Stopped unexpectedly at deploy.sh:502 … Please report it` was printed above every `Deploy failed`.

### Fixed

- **The report**: an app made for a copy of `laravel/rust`, on a server whose databases are MariaDB, then a deploy:

  ```
  task rust:driver
  The database of this app is MariaDB (DATABASE_URL in ~/shared/.env) and the binary of this
  repository would have no driver for it: laravel-rust is built with database-postgres, and
  MariaDB needs database-mysql. Stopped before the build …
  [ERROR] Stopped unexpectedly at deploy.sh:502 in _deploy_run() (exit 255): deploy_log_tee "$lf"
          Nothing after it ran. Please report it: https://github.com/cipi-sh/cipi/issues
  [ERROR] Deploy failed (exit 255)
  ```

  and a domain that answered 502, as it does until an app of this kind has a first release. The stop was 5.23.1's, and was right about the binary; what it asked for was not something everybody can do.
  - **The driver the build lacks is added to it.** `rust:driver` still asks cargo which features the build has (`cargo metadata`) before the frontend and the build. When the one `DATABASE_URL` needs is not among them, it asks again with the feature added — `--features <dependency>/<driver>`, the dependency by the name `Cargo.toml` gives it — and when cargo says the build has it, `rust:build` builds that way. It is what naming the feature in `Cargo.toml` does. The deploy says so: `Database driver database-mysql — added to this build by Cipi (cargo build --features laravel-rust/database-mysql): the database of this app is MariaDB, and Cargo.toml builds laravel-rust with database-postgres`.
  - **The repository is not changed**, and neither is its `Cargo.lock`: nothing is written into the release but what the build writes. A lock that is committed is still built `--locked`.
  - **Every driver, either way round**: `database-mysql` for `mysql://` and `mariadb://`, `database-postgres` for `postgres://` and `postgresql://`, `database-sqlite` for `sqlite:`. A build that has its driver is built as the repository says, with nothing added.
  - **Where cargo cannot add it, the deploy stops before the build, as it did** — and says why: `laravel-rust` is not a dependency of the package cargo builds in the repository (a workspace without a root package, a crate of the app's own in between, an optional dependency), or cargo did not take the feature (a `laravel-rust` that has none by that name, a registry it could not reach) — then with cargo's own words under the message. The three ways out are the same: the feature in `Cargo.toml`, PostgreSQL, or no `DATABASE_URL`.
  - **Recipes already written** get the two tasks — `rust:driver` and `rust:build`, defined again at the end of `deploy.php` (migration 5.23.3; Deployer runs the last definition, and `rust:driver` keeps the one hook it has). A `deploy.php` whose `rust:build` is not the one Cipi wrote is left as it is and named, with the command that writes it again.
  - **What is said when the app is made**: the create summary on MariaDB is no longer a warning about a first deploy that stops, the comment above `DATABASE_URL` in the app's `.env` no longer says the feature *must be* in `Cargo.toml`, and `cipi rust help` says what happens on another engine.
- **`Stopped unexpectedly … Nothing after it ran. Please report it` above `Deploy failed`.** Cipi reports a command that ends it where nothing checks (5.13.1), through bash's `ERR` trap — which bash also runs where `set -e` is off. Deployer is run that way on purpose: its exit status is read on the next line, and everything after it ran — the log, the notification, "Deploy failed". Since 5.13.1 a deploy that failed, or a rollback, or the `cipi.yml` step of a deploy, was reported twice, the first time with a line number in Cipi and a link to its issues. The trap is silent where errexit is off, and what fails there no longer uses up the one report: a stop nobody checked afterwards is still said.

- **In the panel (cipi/gui 4.14.3**, which `cipi self-update` brings to the server the panel is on): the create form of a Laravel Rust app says what the deploy does about the driver, where it warned of a first deploy that stops; a deploy that does stop for want of one has that as its error, with hints of its own; and on a server that still prints the line above, it is no longer taken for the error of the job. The whole of it is in cipi/gui's changelog.

### Notes

- **An app whose deploy stopped at `rust:driver`** — the one of the report: after the update, `cipi deploy <app>`. Nothing to change in the repository or in the app. The first build compiles every crate (several minutes); the 502 ends when that release starts.
- **PostgreSQL is still what a new Laravel Rust app gets where it is installed** (5.23.1), and the skeleton as it is needs nothing added there. `--engine=mariadb`, or a server without PostgreSQL, is the case this release is for.
- **A committed `Cargo.lock` does not list the crates of a driver the repository does not build**, and `--locked` does not refuse them: cargo resolves them for that build and leaves the lock as it is (checked with cargo 1.97 on a local registry: a lock made without the driver, `cargo build --release --locked --features …`, the driver compiled, the lock byte for byte the same). To have them pinned like everything else, name the feature in `Cargo.toml` and commit the lock — the deploy then adds nothing.
- **The feature is added to the build, not to the app's code**: an app that names its driver or writes SQL for one engine is not made to work on another by it. Laravel's skeleton does neither — its connection takes `DATABASE_URL` and the framework picks the driver by the URL's scheme among the ones compiled in (read in `laravel-rust` 0.1.3: `mysql://` and `mariadb://` are the MySQL driver's; its own CI builds every driver together and runs the database tests on MySQL 8.4 and MariaDB 11.7).
- **Not run on a real server, and the framework itself is not compiled here** (no access to crates.io from where this was written). `tests/verify-5.23.3.sh` (95 checks) runs the recipe's tasks through a Deployer of twenty lines with this machine's cargo, on a crate that depends on a local `laravel-rust` whose drivers are compiled in or out by its features: the binary of the release prints which it has — `postgres,mysql` for the skeleton's `Cargo.toml` on MariaDB — with and without a committed lock, under another dependency name, and for each case that stops. The recipes 5.23.0 and 5.23.1 wrote are in `tests/fixtures`, updated by the migration and deployed the same way. The trap is run through the real `cipi` script on a stand-in for Deployer's pipeline.

---

## [5.23.2] — 2026-12-02

**An app nobody chose a branch for deploys a branch its repository has.** `cipi app create` without `--branch` meant `main`, whatever the repository called its branches: an app made for Laravel's own Rust skeleton — one branch, `0.x` — failed its first deploy at `fatal: not a valid object name: main`.

**The panel: Copy and MD in the output of a finished job work again**, and its create form no longer fills in `main` (cipi/gui 4.14.2, which `cipi self-update` brings to the server the panel is on).

### Fixed

- **The report**: a Laravel Rust app made from the panel for a copy of `laravel/rust`, then a deploy:

  ```
  run cd /home/rust/.dep/repo && (/usr/bin/git archive main | tar -x -f - -C /home/rust/releases/1 2>&1)
  err fatal: not a valid object name: main
  tar: This does not look like a tar archive
  ```

  and a domain that answered 502 — an app of the Node family has nothing behind nginx until its first release starts. Neither the project nor the build was at fault: the app pointed at a branch the repository does not have, and nothing had asked the repository.
  - **Without `--branch`: `main` when the repository has one, else the branch the repository calls its default** — the one `git clone` checks out — else its only branch. A repository with `main` is deployed from `main` as before, whatever its default. Asked of the repository (`git ls-remote --symref`) once the deploy key is in place and before the branch is written anywhere: the `.env`, the app's entry, the recipe and the webhook get one name. The create says which it took.
  - **When the key cannot read the repository yet** — it is added by hand, after the create — `main` is taken on trust and marked (`branch_assumed`). The first deploy that can read the repository asks, sets the branch as `cipi app edit --branch` would, and says so. Once.
  - **A branch somebody chose is never changed**: `--branch=`, `cipi app edit --branch`, `deploy.branch` of `cipi.yml`, a panel or a script that sends it by name. Choosing ends the assumption.
  - **The wizard** asks `Branch [main, or the repository's default]`: Enter leaves it to the repository, a name typed is a choice.
- **A branch that is not there is said with the ones that are.** At `cipi app create` and `cipi app edit --branch`: `Repository reachable, but it has no branch 'main'` — `It has: 0.x (default)`. Under "Deploy failed", in place of git's line and tar's two: `The repository has no branch 'main'. It has: 0.x (default)` and `Point the app at one, then deploy again: cipi app edit rust --branch=0.x` — the branches read from the copy of the repository the deploy has just updated, as the app user. For every type of app.
- **In the panel (cipi/gui 4.14.2)**: after a job had been followed live — `cipi · app-create`, a deploy — the *Copy* and *MD* buttons of its output did nothing (`Alpine Expression Error: raw is not defined`); on Livewire 3 a terminal that is drawn again copied the text it had first, and the clock of a finished job kept counting. The branch field of the create form is empty unless filled in, and a failed deploy names a missing branch or a refused key as what it was. The whole of it is in cipi/gui's changelog.

### Notes

- **An app that is already on a branch its repository does not have** — the one of the report: `cipi app edit <app> --branch=0.x`, then deploy; in the panel, the branch under Overview → Configuration. Its branch was sent by name, so nothing changes it by itself; the failed deploy now says the command.
- **Laravel's Rust skeleton, as it is**: branch `0.x`, and the PostgreSQL driver alone (5.23.1). An app made for it without `--branch` and without `--engine`, on a server that has PostgreSQL, needs nothing changed in the repository.
- **What a Git host has to say**: the default branch comes from the `symref` of `HEAD` in its answer to `git ls-remote` — GitHub gives it (checked on the repository of the report); it is what `git clone` goes by everywhere. A host that does not give it names no default: an only branch is taken, several are not guessed among, and `main` stays.
- **The panel without waiting for the update**: `cipi gui update`, on the server the panel is on. No migration; nothing restarts.
- **Not run on a real server or against a real forge.** `tests/verify-5.23.2.sh` (49 checks) makes its repositories with this machine's git — Laravel's skeleton as it is, `main` with another default, no `main`, no default named, eleven branches, one that cannot be read — and runs the choice at create, the first deploy of an assumed branch, and the note under a failed deploy over the log of the report, word for word. `cipi app create` itself is not run end to end there: the order of its steps is read from the source.

---

## [5.23.1] — 2026-12-02

**A Laravel Rust app whose database has no driver in its binary is stopped before the build, not after it.** The first deploy of Laravel's own skeleton on a server whose databases are MariaDB compiled every crate — ten minutes — and then ended at ``database connection `postgres` uses an unsupported or disabled driver``.

### Fixed

- **The report**: an app made with `cipi app create --rust` (or the panel) on a server with MariaDB, the repository Laravel publishes (`laravel/rust`), a deploy. The driver of a Laravel Rust app's database is not chosen when the app runs: it is a Cargo feature of `laravel-rust` (`database-postgres`, `database-mysql`, `database-sqlite`), compiled in, and the skeleton enables `database-postgres` alone. The app's `DATABASE_URL` was `mariadb://…` — the server's default engine. (`postgres` in the error is the name of the framework's default connection, whatever its URL.) Cipi knew: `rust:config` warned, from a `grep` of `Cargo.toml` — one line of a log, and then the build went on.
  - **`rust:driver`**, a task of its own after `rust:config`: before the frontend and before `cargo build`, it asks cargo which features of `laravel-rust` the build has (`cargo metadata`, reduced by `jq` to that one package) and, when the driver `DATABASE_URL` asks for is not among them, **stops the deploy** — seconds in, not minutes — saying what the binary would have, what the database needs, and the ways out: add the feature to `Cargo.toml`; or a PostgreSQL database, which the skeleton is built for (`cipi db install pgsql`, `cipi db create --name=… --engine=pgsql --app=<app>`, its URL in `DATABASE_URL`); or, for an app that does not read `DATABASE_URL`, take the line out of its `.env`. The URL itself is never printed.
  - **What cargo resolves, not what `Cargo.toml` seems to say**: a workspace dependency, a default feature of the app's own that turns the driver on, a comment that names the feature and enables nothing — each read as the build reads it. What cargo reports is the build's features or more (it counts dev-dependencies too), so a stop is never a false one; an app whose driver only a test enables is found after the build, as before.
  - **`Cargo.lock`**: one that is committed is read with `--locked` and not touched; a repository without one is left without one (`rust:build` tells the two apart by the file).
  - **Where cargo cannot say** — it fails (the build will say why), or `laravel-rust` is not among the packages — it is the old warning, from what `Cargo.toml` names, and the deploy goes on.
  - **Recipes written before**: migration 5.23.1 appends the task to `deploy.php` of every Laravel Rust app (`deployer_rust_driver_ensure_hook` — the lines of the recipe the app would be given today, nothing rewritten). A `deploy.php` edited by hand is left as it is and named, with the command that writes it again.
- **A new Laravel Rust app's database is PostgreSQL where the server has it.** Without `--engine`, `cipi app create --rust` took the server's default — MariaDB — and with it a database the skeleton cannot open. It now takes PostgreSQL when PostgreSQL is installed (at a terminal with both engines, the menu starts there); `--engine=mariadb` is still what it says, a server without PostgreSQL still gives MariaDB, and every other type of app is unchanged. `cipi sync` names the engine of the source, as before.
- **The create summary says it where it is read**: on MariaDB or MySQL the `Cargo.toml` line is a warning — the feature to add *before the first deploy, which stops without it* — with the PostgreSQL way next to it (`cipi db install pgsql`, `--engine=pgsql`). It was one dim line among fifteen.
- **A deploy the Git host refused** ended at `Permission denied (publickey)`, in the host's words. Under "Deploy failed", in Cipi's: the repository does not have this app's deploy key (`cipi deploy <app> --key` shows it) — and a public repository needs none when it is given by its `https://` address (`cipi app edit <app> --repository=https://…`). For every type of app.

### Notes

- **An app that is already there, on MariaDB, with Laravel's skeleton**: either fork the skeleton and put `database-mysql` among the features of `laravel-rust`; or give the app a PostgreSQL database — `cipi db install pgsql`, `cipi db create --name=<name> --engine=pgsql --app=<app>`, then `DATABASE_URL=postgres://<name>:<password>@127.0.0.1:5432/<name>` with `cipi app env <app>` — and deploy again: the build is in the cache, so that deploy takes seconds.
- **Still not run against the real framework.** `cargo metadata` was run for real — this machine's cargo — on crates that depend on a local package named `laravel-rust` with the feature names of the framework (0.1): the skeleton's line, a workspace, features of the app's own, a committed lock. The real crate, and its several hundred dependencies from crates.io, were not resolved here; `jq` is on every server Cipi installs.
- **The panel**: cipi/gui 4.14.1 starts the create form of a Laravel Rust app from PostgreSQL where the server has it, and says what another engine needs. A panel before it sends the server's default engine by name, which Cipi takes as asked — the deploy then stops at `rust:driver`.
- `tests/verify-5.23.1.sh` (61 checks): the task run through a Deployer of twenty lines (the report as it was; PostgreSQL; MySQL and MariaDB with the feature; a MySQL-only build on PostgreSQL; a comment; the app's own features, default and not; a workspace; a committed lock; no `laravel-rust`; a failing cargo; no `DATABASE_URL`; SQLite; another scheme), the block appended to a recipe from before (once, word for word, not to a file edited by hand or closed with `?>`, not to other types) and a deploy with it, migration 5.23.1 three ways, the engine chosen with and without PostgreSQL and `--engine`, the note under a refused deploy. `tests/verify-5.23.0.sh` follows the check to its new task.

---

## [5.23.0] — 2026-12-01

**An exact name is answered by its own app, also under another app's wildcard.** With `*.example.com` on one app and `crm.example.com` on another, `https://crm.example.com` was answered — often, not always — by the wildcard's app.

**WordPress and Symfony, with zero-downtime releases.** `cipi app create --wordpress` and `cipi app create --symfony`: the same releases, shared folder, atomic switch and rollback as a Laravel app, with what each framework needs.

**Laravel Rust, compiled on the server and switched blue/green.** `cipi app create --rust`: the app Laravel for Rust compiles to — one binary that serves HTTP itself — built at every deploy, started beside the release that is serving and given the traffic only once it answers. Experimental, as the framework is in beta.

**WP-CLI, Claude Code and OpenClaw in `cipi package`.** Three developer tools, each installed on request as a command and nothing more.

### Fixed

- **A name under another app's wildcard reached the wildcard's app over HTTPS.** nginx chooses a server among the servers of the socket a request came in on, and an exact name wins over a wildcard only when both are there. A vhost of Cipi is on :80 always, on :443 once its app has a certificate, and on 443/udp with HTTP/3 on. So when the app of `*.example.com` had HTTPS and the app of `crm.example.com` had not — no certificate yet, one that failed, or (HTTP/3 on) a vhost that does not answer QUIC, like the panel's, which certbot writes — every HTTPS request for `crm.example.com` was the wildcard's app's, served with its certificate, which is valid for that name. Plain HTTP reached the right app. "Not always": the browser decided — a link typed without `https://` and not upgraded, one with it, a browser that upgrades on its own or remembers HSTS, an HTTP/2 or HTTP/3 connection opened for a tenant and reused for every name its certificate covers.
  - **The guard**: one file, `/etc/nginx/sites-available/~cipi-wildcard-guard` (enabled with a link), that holds each such name on the socket its own vhost is missing from: the TLS handshake is refused there (a browser goes back to plain HTTP, where the app is) and a request that arrives on a connection opened for another name gets `421 Misdirected Request` (the browser opens a new one). nginx's own matching: `*.example.com` covers every name ending in `.example.com`, at any depth, and not `example.com`; a nested wildcard (`*.crm.example.com`) is held too; names of the wildcard's own file are its app's business and left alone; a name served on another port only is not a web vhost.
  - **Written from what nginx loads** (sites-enabled and conf.d: Cipi's vhosts, the panel's, any other), before every reload Cipi makes (`reload_nginx`), after every vhost it writes, and with HTTP/3 on and off. A name that gets HTTPS of its own leaves the file; a wildcard that goes takes it with it; nothing to hold, no file.
  - **It never stops nginx**: a guard nginx would not load is taken out again, with a warning; nothing on an nginx older than 1.19.4 (`ssl_reject_handshake`). The file sorts after every vhost (`~` comes after letters and digits): a vhost that takes a name on 443 before the guard is written again is the one nginx keeps.
  - **Migration 5.23.0** writes it once and reloads nginx when it changed, naming what it holds. Nothing changes on a server without a wildcard, or where every name under one has HTTPS.
  - **One address family, and unix sockets**: 443 over IPv4 and over IPv6 are two sockets (and two more for QUIC), each with its own list of servers. A vhost edited by hand that answers `listen 443 ssl;` and not `listen [::]:443 ssl;` — Cipi writes the two together — is on one of them only: over the other family its name went to the wildcard's app, which is "often, not always" as a browser's choice between the two has it. The guard holds a name on exactly the sockets its vhost is missing from (`ipv6only=off` counts as both). A server that listens on a unix socket is not a name on the web, and is left to the wildcard.
  - **Said when it happens**: `cipi app create`, `cipi alias add` and `cipi app edit --domain` name each new name that falls under another app's wildcard and is held until the app has its certificate, with the command that ends it — instead of leaving it to a browser's error page.
- **`cipi worker add` on an app that is not Laravel** (custom, Node, and now WordPress, Symfony, Laravel Rust) wrote a Supervisor program for `php artisan queue:work` in `~/current`, which Supervisor restarted until it gave up. It is refused, and a Laravel Rust app is told where its own worker is.
- **A new domain did not reach WordPress or Symfony**: `cipi app edit <app> --domain=` updated `APP_URL` in `shared/.env` and nothing else, so a WordPress app kept redirecting every request to the old domain (`WP_HOME`, `WP_SITEURL`) and a Symfony one kept generating URLs for it (`DEFAULT_URI`). The three follow the domain; Bedrock's `/wp` is kept.
- **Node apps never got the release numbering guard**: `deployer_release_name_ensure_hook` skipped every custom app, and a Node app is one. The recipe of a Node app (and of a Laravel Rust one) now has it, as its comment always said. The deploy-audit hook added without a type (`cipi sync`, migration 5.4.0) is the releases one for Node, WordPress and Symfony apps, not a custom app's.
- **`cipi app webhook recreate <app> --rotate-secret` on a Node app** wrote the new secret to `shared/.env`, which Cipi's receiver does not read: the provider signed with the new one, the receiver checked the old one, and every push was refused until the next branch change. It now writes `~/.cipi/webhook.json` (and does the same for the new WordPress and Symfony apps).

### Added

- **`cipi nginx wildcards [--json]`**: the names the guard holds, under which wildcard, whose vhosts, which sockets (`sockets` in the JSON: `tcp4`, `tcp6`, `quic4`, `quic6`) — and the command that gives each its own HTTPS (`cipi ssl install <app>`). **`cipi nginx wildcards sync`** writes it again and reloads, for a vhost edited by hand.
- **`cipi app create --wordpress`** (or `--framework=wordpress`, or *WordPress* in the menu):
  - **Releases from Git**: the commit in `releases/<n>`, Composer's packages when the repository has a `composer.json`, the asset build when the app has one (`--node-build`), a check that the release has a WordPress to serve (`index.php`, `wp-settings.php`) — then `current` moves. A deploy that fails leaves the site as it was; `cipi deploy <app> --rollback` goes back one release.
  - **`shared/`**: the uploads (`wp-content/uploads`), the `.env` with the database, the eight salts (64 letters and digits each), `WP_HOME`, `WP_SITEURL`, `WP_ENVIRONMENT_TYPE` — and Cipi's `wp-config.php`, which reads it and is linked into every release in place of any `wp-config.php` of the repository. So `cipi app env <app>` and the panel's `.env` editor change WordPress's configuration.
  - **Bedrock** (`--docroot=web`, or *Bedrock* in the menu): served from `web/`, WordPress in `web/wp`; `.env` and `web/app/uploads` shared, Bedrock reads the `.env` itself.
  - **A database** named after the app, on MySQL/MariaDB (WordPress has no other): `--db=NAME` for another name, `--no-db` for none, `--engine=pgsql` refused.
  - **The first `.env`** also has `WP_DEBUG_LOG=false` and `WP_DEBUG_DISPLAY=false` beside `WP_DEBUG=false` — errors neither shown to a visitor nor written under the document root until asked — and `CIPI_PHP_VERSION` and `CIPI_DEPLOY_BRANCH`, as a Laravel app's has them.
  - **The code comes from Git**: `DISALLOW_FILE_MODS` and `AUTOMATIC_UPDATER_DISABLED` in the `.env` — a release is replaced whole at the next deploy, and a plugin installed from wp-admin would be gone with it. WordPress's cron runs every minute from the app's crontab (`DISABLE_WP_CRON`), not on page views.
  - **The vhost**: WordPress's permalinks, `robots.txt` from WordPress when there is no file, no PHP from the uploads (classic or Bedrock), `$realpath_root` so a request is served by one release or the other, never half of each.
  - **The object cache** (`cipi cache <app> object on`) writes its lines into `shared/wp-config.php`. Not on Bedrock, whose configuration is in Git.
- **`cipi app create --symfony`** (or `--framework=symfony`, or *Symfony* in the menu):
  - **Releases from Git**: `composer install --no-dev`, the asset build when the app has one, AssetMapper (`importmap:install`, `asset-map:compile`) when it is installed, the prod cache warmed (`cache:clear`), Doctrine migrations when the bundle is there (`cipi app deploy-config <app> --no-migrate` turns them off) — then `current` moves.
  - **`shared/`**: the `.env`, linked into each release as `.env.local` — the `.env` committed in the repository keeps its defaults and the server's values win. Written at create with what a Laravel app's first `.env` has, under the names Symfony's recipes read: `APP_ENV=prod`, an `APP_SECRET`, `DEFAULT_URI`; `DATABASE_URL` for **a database named after the app** (MySQL/MariaDB or PostgreSQL; `--db=NAME` for another name, `--no-db` for none), with the server's version in it (`serverVersion`), so Doctrine does not have to connect to learn it; `MESSENGER_TRANSPORT_DSN=doctrine://default`, messages kept in that database; `REDIS_URL` for **a Valkey instance of the app's own** (`--valkey=shared` for the server's; none on a server without Valkey); `MAILER_DSN=null://null` — nothing is sent until a transport is set, as with a Laravel app's `MAIL_MAILER=log`. `var/log` and `var/sessions` shared, `var/cache` each release's own. A `.env.local.php` in the repository is reported: Symfony would read it instead.
  - **Messenger workers and the Scheduler**: `cipi worker add <app> --queue=async` runs `messenger:consume async` of the live release under Supervisor (`--processes=`, `--timeout=` for `--time-limit`, `--memory=`), and `cipi worker list|remove|restart|edit` treat it as they treat a Laravel worker. The Scheduler is a transport too: `--queue=scheduler_default`. With the app: `cipi app create --symfony --worker[=async,high] --scheduler[=name]`. Not on by default — Messenger and the Scheduler are components an app may not have — and a deploy that finds one installed with no worker says so. Every deploy, and a rollback, lets each worker finish the message in hand and starts it again on the release that is live.
  - **The vhost**: Symfony's front controller as its documentation writes it — every path that is not a file goes to `index.php`, no other `.php` runs.
  - `cipi app logs <app> --type=laravel` reads `var/log`, the app's own log.
- **Both**:
  - **A Git webhook of Cipi's**, as for Node apps: no package to install in the project. The secret is checked by `/usr/local/share/cipi/webhook.php`, run by the app's own pool, which may read that one folder outside the home (`open_basedir`). The provider's hook is registered at create when its token is saved (`cipi git`).
  - `cipi app deploy-config <app>` (keep releases, the two clocks, the pre-deploy snapshot of the app's database, the asset build; Symfony: migrations), `cipi app env <app>`, `cipi deploy <app> --rollback`, the deploy audit, the release numbering guard.
  - **Backups** take `shared/` (uploads, `.env`, logs): the code comes back from Git. The nightly scan looks at the uploads in `shared/`.
  - In apps.json a custom app — so everything Laravel-only refuses it, as before — with `"framework": "wordpress" | "symfony"` and its `docroot`; `apps-public.json`, the panel's view, carries `framework`. `cipi app list` shows `fpm-wordpress` / `fpm-symfony`, `cipi app show` the type, the webhook and the live release, `cipi domains` the type (and *Node* for Node apps, which were listed as *Custom*).

- **`cipi app create --rust`** (or *Laravel Rust* in the menu) — a [Laravel for Rust](https://laravel.com/rust) app, from its Git repository:
  - **A member of the blue/green family** Node servers started: two Supervisor programs on two localhost ports, and `cipi-node-switch` between them. A deploy starts the new binary on the idle slot, waits for the health route (`/up`, every new app's; `--health-path=` for another) to answer below 500, moves nginx, lets the old process finish its requests (Laravel waits up to 20 seconds; Supervisor gives it 30) and stops it. A release that never answers is stopped and the old one keeps serving. `cipi node status|restart|logs <app>`, the rollback, the Git webhook of Cipi's and the deploy audit work as for a Node server.
  - **The deploy** (`lib/deployer/rust.php`): the frontend when the repository has a `package.json` (packages as locked, then `npm run build`, or `--build=`), `cargo build --release` — `--locked` when `Cargo.lock` is committed, at low priority, with a target directory kept between releases (`~/.cache/cipi-rust/target`: outside the releases, and outside `shared/`, which is what a backup takes), so a deploy compiles what changed — the binary of `Cargo.toml` copied into the release as `bin/app`, then `bin/app migrate --force` before the switch (`cipi app deploy-config <app> --no-migrate`). The binary is found from `cargo metadata`: the only one, or `default-run`; with several and nothing to choose by, the deploy stops and names both ways out (`cipi app edit <app> --rust-bin=`). Every release has its own binary: a rollback starts the one it was built with.
  - **`shared/`**: `.env` — `APP_KEY`, `APP_ENV=production`, `APP_DEBUG=false`, `APP_URL`, `DATABASE_URL` — and `storage/`. The binary reads `.env` itself, with Laravel's own rules; Cipi's launcher gives each process its slot as `SERVER_HOST` and `SERVER_PORT`, which win over the file.
  - **A database** named after the app unless told otherwise (`--db=NAME`, `--no-db`; `--engine=mariadb|pgsql`), with its URL written in the scheme Laravel picks the driver from — `postgres://`, `mariadb://`, or `mysql://` where `cipi db switch mysql` ran. The driver is a Cargo feature of `laravel-rust`: the create summary names the one the server needs, and a deploy warns before the build when `Cargo.toml` does not have it. Without a database: cookie sessions, memory cache, sync queue, no migrations.
  - **A queue worker and the scheduler**, on by default as a Laravel app has them (`--no-queue`, `--no-scheduler`; `cipi app edit <app> --queue=on|off --scheduler=on|off`). The worker is a third Supervisor program — the same binary with `queue:work` — in the release that is serving, moved to the new one once nginx has: a worker runs the code it was compiled with. The scheduler is one cron line, `schedule:run` from `~/current`, and `schedule:interrupt` after each deploy.
  - **Inertia server-side rendering** (`--ssr`; `cipi app edit <app> --ssr=on|off`): a fourth program, `node bootstrap/ssr/app.js` of the release that is serving, on the app's Node; `INERTIA_SSR=true` in the `.env` and `npm run build:ssr` as the frontend build (a build command of your own is left alone, and a deploy that leaves no bundle says so: Laravel would render in the browser, silently). **One app per server**: Laravel Rust reaches the SSR server on `127.0.0.1:13714` and has no setting for another address — a second `--ssr` is refused, naming the app that has it.
  - **Reverb** (`cipi app reverb enable|disable|status <app>`, the command a Laravel app has): the binary's own `reverb:start`, beside the slots, on a localhost port of Cipi's; nginx sends `/app` and `/apps` to it; `REVERB_*` and `BROADCAST_CONNECTION=reverb` in the `.env`, following the certificate and the domain as they do for a Laravel app. It needs the `reverb` feature of `laravel-rust` in `Cargo.toml`. **Laravel documents this server as one for local development** — a single process, connections and channels in memory — and Cipi says so when it is turned on: it suits one server with a moderate number of clients, and every deploy drops the open connections (Echo reconnects). `REVERB_*` can point at any other Reverb server instead.
  - **`rust-toolchain.toml` is followed** (or the older `rust-toolchain`): a deploy reads its `channel` — `stable`, `beta`, `nightly`, a version such as `1.99.0`, a dated nightly — and builds with that toolchain, installed beside the server's stable the first time it is asked for. The recipe reads one word, as the app; root (`cipi-rust-toolchain`, which the app may call for itself and for nothing else) checks its shape and runs rustup. `components`, `targets` and `path` are not used. At most six toolchains beside stable.
  - **Its commands**: `cipi app artisan <app> <command>` runs a command of the binary from the live release, as the app; in the app's shell, `laravel <command>` does the same.
  - `cipi app list` shows `rust`, `cipi app show` the type, the worker and the scheduler; `cipi yml` takes `node.version`, `node.build` and `node.health_path` for it and refuses what would change the kind of app.
- **`cipi rust status|install|update|remove`** and **`cipi rust clean <app>`** — the toolchain: one stable Rust for the server in `/opt/cipi/rust`, installed by rustup (downloaded from static.rust-lang.org and checked against the checksum published next to it, as Node's builds are), with `build-essential` and `pkg-config`. Apps build as their own user with the toolchain's own `cargo` and `rustc` — not rustup's proxies, which would look for a toolchain in the caller's home. It comes with the first `--rust` app; `update` moves to the latest stable and each app is rebuilt by its next deploy; `clean` removes one app's build cache (gigabytes, after a while). `status` lists each pinned toolchain with the apps that build with it (`--json` for the panel); `update` also brings a pinned `beta` or `nightly` up to date; **`cipi rust prune`** removes the toolchains no app builds with any more.
- **`cipi sync` takes WordPress, Symfony and Laravel Rust apps.** An export has the database linked to the app, WordPress's uploads (classic or Bedrock) and Cipi's `wp-config.php` as it was, a Laravel Rust app's `storage/`. An import does not rebuild the app by hand: it runs `cipi app create` with the flags the source's entry stands for — so the toolchain, the slots, the pool and the vhost are the ones a new app gets here — and puts the archive over it: the deploy key the repository already knows, the `.env` with this server's database (and Valkey) in it, the database's data, the shared files, Symfony's workers, and the settings `cipi app edit` and `deploy-config` had changed. What a server owns stays its own: ports, the PHP version, the Valkey instance. Reverb is turned on again by hand, and an app arrives with Inertia SSR off when another app has it here — both said. An app that exists is updated the same way. A plain Node app is still left out.
- **Three developer tools in `cipi package`** — each a command an operator runs in an app's shell. Cipi installs it on request, starts nothing, opens no port and keeps no credentials:
  - **`cipi package install wp-cli`** — WP-CLI 3.0.0, the release's phar, pinned by its SHA-256 like every upstream entry (the pin was checked against the downloaded phar, the release's `.sha256`, the copy in `wp-cli/builds` and its GPG signature). `wp` is a wrapper: **as an app's user it runs on that app's PHP** — the version its PHP-FPM pool is on — and not on the server's own; anyone else gets `php`. It does not ask to update itself (its file is root's): a newer version comes with Cipi. A WordPress app (`cipi app create --wordpress`) gets `~/.wp-cli/config.yml` with the live release's path (Bedrock: `web/wp`), so `wp` works from any folder; in a custom app, `cd ~/htdocs` first.
  - **`cipi package install claude-code`** — Claude Code (`claude`), from **Anthropic's own signed apt repository**, stable channel, as its documentation sets it up: a tool that changes this often is not pinned to a version — a version of months ago is the wrong one to run — so what Cipi pins is **the fingerprint of the key that signs the repository**. The key is downloaded, has to be one key with that fingerprint, and only then is anything written (`/etc/apt/keyrings/claude-code.asc`, `/etc/apt/sources.list.d/claude-code.list`); apt then reads the index of that repository alone and installs the package. A key that is not the pinned one, or a repository apt cannot verify: refused, and every file taken away again. **Updates**: a package from that repository does not update itself, so unattended-upgrades is told to take its updates with Ubuntu's (`/etc/apt/apt.conf.d/52cipi-claude-code`); `cipi package install claude-code` again updates it at once. A list already there for the same repository — the `latest` channel, set by hand — is kept. Every user logs in on their own (`~/.claude`); it acts with that user's rights, so as an app's user it reaches that app only. A warning on a server with less than the 4 GB of RAM Anthropic asks for.
  - **`cipi package install openclaw`** — OpenClaw 2026.11.13, **the CLI only**: from npm, pinned by version (as the pip and gem entries are), into a prefix of its own under `/opt/cipi/packages/openclaw` — never the server's global one — on a Node 24 of Cipi's (`cipi node`, installed when it is not there), with `--engine-strict` and, where npm asks for it (11.16 and later), its install scripts allowed by name. `openclaw` is a wrapper that puts that Node first. **Its Gateway is a daemon, and not Cipi's to start**: `openclaw onboard --install-daemon`, as a user of its own, sets it up as a systemd user service on loopback — the install says so. `cipi node remove 24` is refused while it is installed.
- **`cipi package list --json`**: `source` is `ubuntu`, `upstream` or — new — `vendor` (a vendor's apt repository), and every entry has `channel` (`"stable"` for claude-code, `null` otherwise). A vendor entry has no pinned `version`; `installed_version` is what apt has.

### Changed

- `_create_fpm_pool` takes the app's framework as a third argument (cipi app create, before apps.json has it); without it, it reads apps.json.
- **Cipi's `wp-config.php`** names its `.env` by `__DIR__` and, when that is not where it is, by its full path: WP-CLI does not include the file, it evaluates its text with a path of its own in place of `__DIR__`.
- The package catalog's rule — a PHP package behind every entry — has a second ground, said in `lib/package.sh`: a developer tool an operator runs in an app's shell. Still only commands: no daemon, no port, no credentials kept by Cipi.

### Notes

- **A repository is required** for a WordPress, a Symfony and a Laravel Rust app, as for a Laravel one: each deploy is a release of it. A site uploaded over SFTP, with no repository, stays what a custom app is for — the refusal says so.
- **Laravel Rust — what to know**:
  - **Not run against a real Laravel Rust app.** The framework needs Rust 1.99 and crates.io, and neither was available where this was written. What was run: the recipe's own tasks through a minimal Deployer, with the real `cargo`, on a crate with no dependencies that answers HTTP the way the framework documents (`SERVER_HOST`, `SERVER_PORT`, a command when it has arguments) — build, `bin/app`, `migrate --force`, two binaries with and without `default-run` — and that binary started by Cipi's launcher on a slot's port; `cipi-node-switch` with the worker over stubs of Supervisor and nginx; `cipi rust` over a mirror for curl and a stand-in for rustup-init. The names (`/up`, `SERVER_HOST`/`SERVER_PORT`, `APP_BASE_PATH`, `migrate --force`, `queue:work`, `schedule:run`, `schedule:interrupt`, the URL schemes and Cargo features) are read from `laravel/rust-framework` 0.1.3 and its deployment guide.
  - **In the app's code, not Cipi's**: `middleware.trust_proxies(["127.0.0.1"])` — nginx is in front, on the same server — for `https://` URLs and the visitor's address; `trust_hosts` for aliases on other domains (in production Laravel answers for the host of `APP_URL` and its subdomains only: `cipi app edit --domain` restarts the app on the new one).
  - **Limits**: Inertia SSR for one app per server (the framework's fixed port); the Reverb server is the one Laravel calls a development server; `components` and `targets` of `rust-toolchain.toml` are not installed. The SSR and Reverb programs, like the rest, were not run against the framework itself: their commands and variables (`node bootstrap/ssr/app.js`, `reverb:start --host --port`, `INERTIA_SSR`, `REVERB_*`) are the ones of its documentation and source.
  - **Resources**: a first release build compiles every crate (minutes, an hour allowed per build step) and linking needs memory — `cipi rust install` warns under about 3.5 GB of RAM and swap together. A rollback moves the code back, not the schema: Laravel Rust's migrations go forward only.
- **`cipi sync` of the new types was run over stubs**: the flags of the create, the merged entry, the `.env` and the order of the steps are tested; an import between two real servers was not made. A source on an older Cipi exports these apps without their database and uploads — update it first.
- **A custom app that runs WordPress from `htdocs` stays as it is**: nothing converts it. The new type is for a WordPress in Git; one updated from wp-admin is a custom app.
- **WP-CLI 3.0.0 is of the day of this release**; 3.0.1 is tagged upstream and has no phar published yet — its pin comes with a later release (`scripts/package-pins.sh` now checks WP-CLI's too).
- **What was not run against the real thing**: Anthropic's repository (the key's fingerprint, its URL and the `deb` line are the ones of code.claude.com/docs/en/setup; the install was run over stubs of curl, gpg and apt) and `npm install openclaw` (OpenClaw's version, its Node range and its npm flags are read from its repository at the tag). WP-CLI's phar was downloaded and hashed.
- **OpenClaw after an update of its package**: the Gateway's service is its user's, and names the version it was set up with — `openclaw doctor`, as that user, points it at the new one.
- `tests/verify-5.23.0.sh` (314 checks): the guard's plan over fixture vhosts (an app without HTTPS, with it, the apex, its own names, deep names, nested wildcards and the longest one, another port, no `listen`, HTTP/3 and the panel's vhost), the file it writes, sync (written once, removed, refused by nginx, nginx refusing something else, old nginx), where it is called, `cipi nginx wildcards --json`, migration 5.23.0 three ways; the `.env` of both types, Cipi's `wp-config.php` run by PHP through a release's link to `shared/`, the four recipes as Cipi writes them (`php -l`, shared paths, migrations on and off, the hooks), both vhosts, the pools, the crontabs, WordPress's database engine, backups, the object cache, the scan; the three packages over a mirror and stubs (a phar that is not the pinned one, the wrapper's choice of PHP, npm's flags by npm version, a failed npm, a key that is not the pinned one, two keys in a file, a repository apt refuses, an update, a list set by hand, another `claude` on PATH, removal), and Cipi's `wp-config.php` evaluated the way WP-CLI 3 does it. Not run there: nginx itself, Deployer, WordPress and Symfony — the configuration is what their documentation gives. For this release's second half: one address family and unix sockets in the guard's plan, the note at create; `lib/rust.sh` (the URL of each engine, the `.env` with and without a database, the crontab, `.bashrc`), `cipi rust` install, checksum mismatch, update, status and remove; the Node family's options, state file and `cipi.yml` rules for the framework; the launcher three ways and a Node app's unchanged; the switch — first deploy, second, a release that never answers, a restart, the worker off, a Node app as before; both recipes (`php -l`, order, migrate and scheduler off, `--rust-bin`) and their tasks run for real; the review's fixes (`cipi worker add`, a domain change's variables, a Node recipe's hooks).
- Older tests that count vhost templates or recipes, the package catalog's entries and its methods, or match the nginx completion line, count the new ones (5.2.3, 5.4.0, 5.9.0, 5.14.0, 5.22.0).
- **The panel, the API and the clients**: `cipi/api` validates the three types (`wordpress`, `symfony`, `rust`) and their options on `POST /api/apps`, `cipi/gui` offers them in its create form, and `cipi-cli` and `cipi/sdk` take them — each in its own repository and release. The guard's report (`cipi nginx wildcards --json`, `sync`) and the toolchain (`cipi rust status --json`, `install`, `update`, `prune`, `clean <app>`) are in the panel's whitelist of commands — not `cipi rust remove`. The three packages are installed and removed from the panel like every entry (`cipi package install *`); what it shows for `source: "vendor"` is cipi/gui's to check.

## [5.22.1] — 2026-11-29

**HTTP/2 and HTTP/3 turn on from the panel.** On some servers *Turn on* in the Firewall tab ended with `/opt/cipi/lib/nginx.sh: line 995: /etc/nginx/conf.d/cipi-http2.conf.tmp: Read-only file system` and `Could not write /etc/nginx/conf.d/cipi-http2.conf`, and nothing changed. HTTP/3 the same.

**The panel's PHP-FPM logs of an app that never had a PHP error.** The filter said *No log output returned. On the server run: cipi self-update && cipi api update* on a server that had nothing to update: there was no file to read.

### Fixed

- **`cipi nginx http2|http3 on|off` on a read-only `/etc/nginx`.** The panel runs `sudo cipi …` from php-fpm. Where that unit sees `/etc` read-only — systemd's `ProtectSystem=` or `ReadOnlyPaths=` give it a mount namespace of its own, where `/etc` is read-only for it alone and fine from a shell — or where the kernel remounted `/` read-only after a disk error, every other command of Cipi that writes there tries a remount first (`vault_write`, `cipi basicauth`, `cipi smtp`, `cipi php switch`, `cipi api ip-whitelist`). These four wrote at once.
  - They now check `conf.d` (and HTTP/3 the vhosts' directory) before the first file, with the same remount (`_cipi_remount_rw`).
  - When the remount cannot happen: one error that names the directory, the mount, the remount's own words and the cause — the unit whose sandbox it is, with `systemctl show <unit> -p ProtectSystem -p ReadOnlyPaths`, or the disk, with `dmesg` and `mount -o remount,rw /`. Nothing written, nginx not reloaded, and no bash line number.
  - No change to the panel or its API for this: the message reaches the Firewall tab as soon as the server runs this release (`sudo cipi self-update`, or the nightly update).
- **`~/logs/php-fpm-error.log` is there from the start.** PHP creates an app's error log at the first error a request raises, and a Laravel app — whose errors go to `storage/logs` — may never raise one. `cipi app logs read <app> --type=php` then gave no file, and the panel's PHP-FPM filter read that as a server to update.
  - The file is created, empty, whenever an app's pool is written: `cipi app create`, a PHP switch, `cipi app limits`. As the app user — `~/logs` is the app's, and root does not create files there — with the mode PHP gives it (0644). A file or a link already there is left as it is.
  - **Migration 5.22.1** creates it for every PHP app that has none — Laravel and custom, none named; a Node app has no pool. It says how many, and never stops the update.
  - The panel's own side — an empty file shown as empty, and no *update the server* when the server answered — is cipi/gui 4.13.1 and cipi/api 1.51.1.

### Tests

- `tests/verify-5.22.1.sh` (new): on and off of both over a real read-only bind mount in a mount namespace of its own (`unshare -m`, what `ProtectSystem` makes); a remount that is refused, in a namespace and on the disk; only the vhosts' directory read-only; and the same commands where nothing is read-only. The mount checks need root.
- The same file: `app_php_error_log` (an empty file of the app user's, 0644; a file or a link already there untouched, a link to a file of root's not followed), the call in `_create_fpm_pool`, `cipi app logs read --type=php` giving the file with 0 lines, and migration 5.22.1 over real app users — a Node app left out, no app named, run twice, an unreadable `apps.json`.

## [5.22.0] — 2026-11-29

**Backups run again.** From 5.19.1 to 5.21.0 `cipi backup run` stopped at its first step on a server that had a backup profile: on those versions no backup was made — not the scheduled ones, not one started by hand or from the panel (#577). This release fixes it, and at the update runs the profiles that are behind.

**HTTP/2 and HTTP/3, when you ask for them.** A vhost of Cipi is `listen 443 ssl;`: HTTP/1.1 over TLS, with nginx's HTTP/2 and HTTP/3 code out of reach — which is why most of nginx's security releases of this year did not concern a server Cipi set up. That stays the default. Each of the two is now one setting for the whole server, off until someone turns it on (#575).

### Fixed

- **`cipi backup run` made no backup on a server that had a profile (5.19.1 → 5.21.0, #577).** The run ended at once with `Stopped unexpectedly at backup.sh:1281 in _bk_run() (exit 1): return 1`, before a file was read or a database dumped: the scheduled runs (the message is in `/var/log/cipi/backup.log`), `cipi backup run` in every form — `--profile=<name>`, `<app>`, `--dry-run` — and the runs started from the panel (`--detach`). `cipi backup profile list` stopped the same way, and `cipi backup status` after its list of destinations.
  - **Who**: every server with backups set up, from its update to 5.19.1, 5.19.2, 5.20.0, 5.20.1 or 5.21.0 — the first is of 2026-11-28 — until its update to this release. On those versions there is no way to make a backup with Cipi. The runs made before are whole and where they were: `status --json` (the panel's page), `list`, `verify`, `prune`, `check`, `destination`, `configure` and `profile show|add|edit|remove|enable|disable` were not affected.
  - **Why nobody was told**: a run that stops there never gets to the notification of a failed backup. The watchdog (`cipi backup check`, every hour) reports a profile after twice its interval — two days for a nightly one.
  - **Why**: 5.19.1 gave the function that makes the nightly profile of a first setup (`_bk_ensure_default_profile`) a status that says whether it made one, for `profile_created` in `cipi backup configure --json`. "There is a profile already" became status 1 — and `run`, `profile list` and `status` call it on a line of its own, where under cipi's `set -e` a status of 1 ends the command. Its status is 0 again when there is nothing to make, and `configure` reads whether the profile was made from a variable.
- **Migration 5.22.0 runs the profiles that are behind.** With the fix alone the next backup would be at the profile's next slot: the following night for a nightly profile, the following week for a weekly one. On a server that comes from 5.19.1 – 5.21.0 the update runs, in the background and one after the other (`cipi backup run --profile=<name>`, output in `backup.log`), each enabled profile whose last run — ended well or not — is older than its own interval, and says which ones it started; `cipi backup status` says when they are done.
  - **Not run**: a profile that is disabled, that is running, within its interval, or made less than one interval ago. Nothing on a server that comes from another version, or without backups.
  - **It cannot stop the update**: what cannot be read or started is said, with the command (`cipi backup run`), and left to the schedule.
  - **What it cannot give back**: the hours a server spent on those versions have no run — `cipi backup list` shows the gap.

### Added

- **`cipi nginx http2 on|off|status [--json]`**: one file, `/etc/nginx/conf.d/cipi-http2.conf` (`http2 on;`). Every HTTPS vhost nginx loads — the apps, the panel, its API — answers HTTP/2 to a client that asks for it and HTTP/1.1 to the others. No vhost is written, so there is nothing a later rewrite could lose.
- **`cipi nginx http3 on|off|status [--json]`**: QUIC on 443/udp, for every app with a certificate.
  - **The socket**: `/etc/nginx/conf.d/cipi-http3.conf`, a server block that holds 443/udp with its options (`reuseport`, which nginx takes once per address — so not in a vhost, which may go away) and is its default server: a QUIC connection that names no app is refused in the handshake, as `cipi nginx default-server` does for TCP.
  - **The vhosts**: each server block Cipi put on :443 gets `listen 443 quic;` and `listen [::]:443 quic;` next to `listen 443 ssl;`, and `Alt-Svc: h3=":443"; ma=86400` — the header a browser learns HTTP/3 from, since its first request is always over TCP. The header is at server level and, where a location has headers of its own (the HTML and the build assets of a static or SPA Node app), after those too: nginx gives a location its server's headers only when it sets none itself.
  - **Kept across rewrites**: the lines are written by one function (`nginx_vhost_http3`, `lib/common.sh`) at `http3 on` and whenever a vhost is written again (`nginx_vhost_apply_tls`) — a new alias, a PHP switch, a certificate, the page cache. An app that gets its certificate later answers HTTP/3 from then on. `off` takes the lines out and gives back each vhost byte for byte.
  - **The firewall**: 443/udp is opened in UFW as HTTP/3's own rule (`cipi-http3`) and closed by `off`. `cipi firewall remove 443 --proto=udp` names the command that closes it.
  - **What it leaves alone**: the panel and its API (their vhosts are certbot's; HTTP/2 reaches them, HTTP/3 does not); an app without a certificate; a vhost on HTTPS that is not written the way Cipi writes it, which is named in the output and in `status` (`without`).
- **Not on an nginx that lacks the fixes.** Turned on, nginx's HTTP/2 and HTTP/3 fixes are what stands between a stranger and the server: both are refused on an nginx below its security floor and on the Ubuntu archive's build (which has no `http2` directive and no HTTP/3 at all, and which Cipi's nightly update does not reach) — `cipi nginx upgrade` first. `--force` gets past the floor at the server's shell, never from the panel.
- **Every change is tested before nginx reloads.** `nginx -t` refuses: every file is put back as it was and nginx's reason is shown. QUIC already configured by hand, or `http2 on;` in a file of your own, is found and named instead of being written over. And one thing `nginx -t` cannot see: 443/udp held by another program is found only by the reload, which then keeps the configuration it had and says so in its error log alone — so after the reload Cipi asks who listens on 443/udp, and when it is not nginx every file goes back.
- **A Zero Trust lock closes 443/udp with 80/443.** `cipi zt lock http` and `cipi zt tailscale|netbird lock http` dropped the TCP rules only: with HTTP/3 on, 443/udp left open would have been a way to the apps around the lock. Every lock now closes it, every unlock (and `cipi zt disable`) opens it again where HTTP/3 is on, `cipi nginx http3 on` under a lock leaves it closed and says who holds it, and `cipi firewall allow 443 --proto=udp` is refused under a lock as 443/tcp always was. Nothing is lost: Cloudflare reaches an origin over TCP only and gives visitors HTTP/3 from its edge, and the mesh interface is open as a whole.
- **`cipi firewall status --json` carries `protocols`**, for the panel's Firewall tab (cipi/api 1.51.0, cipi/gui 4.13.0): `http2` and `http3`, each with `enabled`, `available` and the `reason` when this nginx cannot do it, and `elsewhere` (config files Cipi did not write that turn it on); for HTTP/3 also `https_vhosts`, `vhosts` and `without`, `udp` (`open`, `closed`, or `no-firewall` when UFW is not active) and `held_by` (`cloudflare`, `tailscale`, `netbird`); and `nginx` (version, `patched` | `vulnerable` | `distro`, the floor, and `autoupdate`: whether it gets its patch releases every night). The 443/udp rule reads `managed_by: "http3"`. The panel's sudoers allow `nginx http2|http3 status --json`, `on` and `off`, each spelled out, nothing after them. `cipi firewall status` has a line for HTTP/3's port while it is on.
- **`cipi nginx security`** says of each whether it is on and by whom (Cipi's switch, or configuration Cipi did not write, named), has a red line when either is on over an nginx that is not at the floor, and a line when either is on while nginx's nightly update (`cipi autoupdate`) is off — `on` says that too, when it is the case.

### Changed

- `cipi nginx default-server`: a default server for QUIC does not count as the one of :443 — it is another socket's — so the catch-all for TCP is still written, and still reported, with HTTP/3 on.

### Notes

- **HTTP/2 and HTTP/3: nothing changes until one of the two is turned on**: a server installed or updated to this release is `listen 443 ssl;`, as before — the migration of this release is about the backups alone. `cipi self-update` rewrites the panel's sudoers, as it does at every update.
- **The backups of a server that is not on this release yet.** The nightly `cipi self-update` (03:50) brings it; until then a server on 5.19.1 – 5.21.0 makes no backup. Sooner: `cipi self-update` — and `cipi self-update --now` where an update delay (`cipi self-update policy`) would hold this release for its hours.
- **Which to turn on.** HTTP/3 without HTTP/2 works, but a visitor whose network blocks UDP then gets HTTP/1.1: the two are usually turned on together, and `http3 on` says so while HTTP/2 is off. A domain proxied by Cloudflare gets HTTP/2 and HTTP/3 from Cloudflare's edge whatever the origin speaks.
- **In front of the server.** A provider's firewall (a cloud firewall, a security group) has to let 443/udp through too; UFW is only the server's own. `status` says when UFW is not active.
- **A reload and HTTP/3.** At a reload (a certificate renewed, a vhost changed) new workers take over 443/udp, and an HTTP/3 connection open at that moment can be cut: the browser opens it again. Connections over TCP finish on their old worker, as before.
- **Bans.** `cipi firewall block` and CrowdSec refuse every protocol to an address, 443/udp included. fail2ban's bans are over TCP — the SSH port, and every TCP port for a repeat offender — so they do not keep an address from the sites over HTTP/3.
- `tests/verify-5.22.0.sh` (140 checks) runs both commands against stubs of nginx (which refuses what nginx refuses about these files: `http2` twice, the socket's options twice), systemctl, ss and ufw: the lines of a vhost on, twice, off and written again; an nginx that cannot or should not; refusals, a port taken and a failed reload with every file back; both kinds of lock; the firewall's JSON; the sudoers. Not run there: nginx itself — the configuration it writes is what nginx's own documentation gives for HTTP/2 and HTTP/3.
- **The backups, tested through the cipi binary.** The backup checks of 5.19.0 loaded the library into a shell without `set -e`, where a status of 1 on a line of its own goes by unnoticed — which is how #577 got through five releases. The ones of this release run `cipi backup …` itself over a sandbox: `configure` twice, `run` in every form with a profile there (a run made and kept, its state, the crontab's line), `profile list`, `status` and ten more commands; then the same run over the function as it was from 5.19.1 to 5.21.0, which stops as the issue reports. The migration is run as `cipi self-update` runs it: from each of those versions and from others, with profiles behind and not, one running, nothing to read, nothing to start them with — it ends well every time. Not run there: a dump of a real database and an upload, which this fix does not touch.

---

## [5.21.0] — 2026-11-29

**OPcache, sized to the server — and given to a pool only when its user may read the file.** PHP's own OPcache is the same on a 1 GB VPS and on a 64 GB server, and a full one says nothing: PHP stops caching what does not fit and compiles it at every request, for every app on that PHP version. Cipi now sizes it for the server's RAM, shows how full it is, and warns when it is full. Looking at it showed something else: the cache of a PHP-FPM is one for all its pools, and PHP gave a script in it to any of them.

### Security

- **A script in OPcache was given to a pool whose user cannot read it.** One PHP-FPM per PHP version serves every app on that version, and its OPcache is shared by all its pools. PHP gives a cached script without opening the file — so neither `open_basedir` nor the permissions of the other app's home were asked: a pool could `include` a PHP file another app had cached (its `wp-config.php`, its `bootstrap/cache/config.php`), which it can read neither on disk nor through any file function. PHP has the check and ships with it off: **`opcache.validate_permission = 1`** is now written for every PHP-FPM, and a cached script is given only to a pool whose user may read the file.
  - **Who was exposed**: a server with two or more PHP-FPM apps on the same PHP version, to PHP code running in one of them (an app that was broken into, a tenant). Octane apps have a PHP and a cache of their own each. Nothing changes for an app that reads its own files.
  - **Migration 5.21.0** writes it for every installed PHP and restarts each PHP-FPM once (see below). `cipi php opcache` says, for each PHP-FPM, whether it runs with the check.
  - Other apps' cached files are still *listed* by `opcache_get_status(true)`, and `opcache_reset()` still empties the cache of every app on that PHP: `opcache.restrict_api` closes both, and breaks the apps that call them — it is left to the server's owner.
- **A campaign link shares its cached copy only with plain values.** A link with tracking parameters only (`?utm_source=…`) is one copy for all of them (5.20.0), written by the first click with that click's values in front of PHP: a page that prints `utm_source` printed the first visitor's to everyone who clicked after — text of a stranger's choosing, markup if the page does not escape it. The values that share the copy are now letters, digits, `. _ ~ * , : @ ! / + | -`, a space or one of those as `%XX`, the bytes of an accented letter, and the `=` that pads the end of an encoded id (`igshid=…==`). A link with `< > " ' & ( ) ; \`, a `%` of anything else, or an `=` inside a value is a query string like any other: never cached, PHP answers it.
  - One place (`CACHE_TRACKING_VALUE` in `lib/cache.sh`) for both maps. The migration writes the maps again, nginx tested before the reload; refused, the maps as they were. The cached pages stay.
  - What it does not change: the copy still carries what PHP made of the first click's (plain) values. A landing page that reads `gclid` or `utm_*` on the server belongs in `cipi cache <app> exclude`.
- **`cipi-cache-clear` checks names with the C alphabet.** sudo lets the caller's `LANG` and `LC_*` through, and `[a-z]` is not the same letters in every language: the helper sets `LC_ALL=C` before it checks the app, the host and the paths. Nothing was found that got through; it no longer depends on that.

### Added

- **OPcache sized for the server's RAM**: `/etc/php/<ver>/fpm/conf.d/90-cipi-opcache.ini`, written when PHP is installed (setup, `cipi php install`) and by the migration.

  | RAM (as the kernel counts it) | memory | strings | files |
  | --- | --- | --- | --- |
  | under 2 GB | 128 MB | 16 MB | 32 531 |
  | 2 GB | 192 MB | 24 MB | 32 531 |
  | 4 GB | 256 MB | 32 MB | 65 407 |
  | 8 GB | 384 MB | 48 MB | 65 407 |
  | 16 GB and more | 512 MB | 64 MB | 130 987 |

  - **A default, under `cipi ini`**: the file is read before `99-cipi.ini`, so `cipi ini set opcache.memory_consumption=1024` stays what it is. `cipi ini` shows the three sizes as *set by Cipi (the server's RAM)* where nothing else set them — before, it showed what the `php` command has, which is not PHP-FPM's.
  - **A ceiling, not a reservation**: the memory is taken from the RAM as scripts are cached. One cache, and one size, per PHP version. The numbers of files are the primes PHP rounds up to.
  - **By RAM because that is what a server can give.** What a cache needs is the code it holds — apps, files, and releases: each deploy is a new folder, so its files enter the cache under new names while the old ones stay until PHP notices. Only the cache knows that, hence the two below.
- **`cipi php opcache [<ver>] [--json]`**: for each PHP-FPM, what it is sized to and by whom (Cipi, `cipi ini`, PHP), the memory and the strings used, scripts and keys, restarts for lack of room, the share of requests found — and *room left*, *nearly full* (over 90%) or *full*, with the `cipi ini set` that gives more room. The `php` command has a cache of its own, so the PHP-FPM is asked: a FastCGI request to the placeholder pool every PHP of Cipi has (`www`, www-data, 0600), for `/usr/local/share/cipi/opcache-probe.php`, which answers with numbers and never the list of the scripts. Nothing is added to nginx; no app's pool is used.
- **`cipi php opcache tune [<ver>]`**: the sizes for the RAM the server has now — after a resize. PHP-FPM is tested, then restarted; refused, the file as it was.
- **`cipi monitor`: the check `opcache`** (on by default, notification `monitor_opcache`): a warning when the OPcache of a PHP version is full, with the numbers and what to run; a recovery when it has room again.

### Changed

- **A limit that is reduced says so.** `cipi app limits --fpm-max-children=80` set 50 and said nothing; so did `--octane-workers` over 16 and `--worker-procs` over 20. The limits are the same, and a warning says what was set.
- **Migration 5.21.0** restarts each running PHP-FPM once, to take the OPcache file — after `php-fpm -t` accepted the configuration. Refused, the file is removed and PHP-FPM is left as it runs. A PHP-FPM that is stopped gets the file and is not started.
- `cipi help php` and the completion: `opcache`, `tune`.

## [5.20.1] — 2026-11-29

**An app reads how its own page cache is set up.** An app's user could empty its cache and purge its pages, but only root could see how that cache is configured — so the WordPress plugin could not tell its admin whether the pages are on disk or in memory, how long they are kept, which paths stay out.

### Added

- **`sudo /usr/local/bin/cipi-cache-clear <app> --status`** ([#566](https://github.com/cipi-sh/cipi/issues/566)) — as the app's own user (or root): the app's own part of `cipi cache <app> --json`, as JSON on one line. `enabled`, `active`, `ttl`, `ttl_seconds`, `size`, `storage`, `in_memory`, `clear_on_deploy`, `exclude`, `exclude_max`, `files`, `bytes`, `suspended`, `supported`, `kind` — and `cipi`, the version of Cipi.
  - **It reads and nothing else**: no page deleted, no setting written, nothing logged. It answers with the cache off too, for a Node app (`supported: false`) and for a suspended one.
  - **Nothing of the server or of the other apps**: not the RAM, not what the other caches take, not a path. What `cipi cache <app> --json` adds to these fields stays root's.
  - **Alone**: `--status` next to a page is refused (exit 2) before anything is purged. What merely looks like it (`--status=json`, `status`) is a page, as before, and refused as not one of the app.
  - **No rule of its own in sudoers**: the one for some pages (`cipi-cache-clear <app> *`) allows it already. The app's own user or root only, and nothing taken from the caller's environment, as for a purge. No migration: `cipi self-update` installs the helper.
  - A Cipi from before answers `not a page of '<app>': --status` (exit 2) — or, with the cache off, that there is nothing to empty: how a plugin tells that the server needs `cipi self-update`.
- `cipi help cache` names it. [Cipi Cache](https://github.com/cipi-sh/cache-wp), the WordPress plugin, shows what it answers under Tools → Cipi Cache.

## [5.20.0] — 2026-11-29

**The page cache, and WordPress.** The links of a campaign are cached as one page instead of one per click; a clear is immediate, however many pages there are; an app can keep its pages in memory; and a WordPress gets an object cache on a Valkey of its own — what the page cache never answers (wp-admin, signed-in visitors, carts) stops asking MariaDB the same things at every request. In the panel (cipi/api 1.50.0, cipi/gui 4.12.0) the app's Cache tab manages all of it, and a Laravel app's own Valkey can be turned on from its page. Asked in [#561](https://github.com/cipi-sh/cipi/issues/561) and [#562](https://github.com/cipi-sh/cipi/issues/562).

### Fixed

- **Every click on an ad was a MISS** ([#562](https://github.com/cipi-sh/cipi/issues/562)). A link with tracking parameters only (`/?fbclid=…`, `/?gclid=…`) was cached, but under its whole URI: a different `fbclid` for every click, so the traffic of a campaign never got a page from the cache and left a copy nobody asked for again. The key of such a link is now the path and a mark of its own, `?cipi-tracking` (the map `$cipi_cache_key_uri`): `/?fbclid=AAA` and `/?fbclid=BBB` are one copy.
  - **Apart from the page without parameters**, never the same copy: what PHP made for an ad click (a lead form that writes the `gclid` in a hidden field) is not shown to the visitors who came without one. The first click on each page is a MISS, the next ones HITs.
  - The path is taken from `$request_uri`, never from `$uri`, which in the location that reaches PHP is `/index.php` already (`try_files`): with it every page would have shared one key.
  - **A longer list**, in one place (`CACHE_TRACKING_PARAMS` in `lib/cache.sh`, read by both maps): `utm_*`, `fbclid`, `gclid`, `gbraid`, `wbraid`, `dclid`, `msclkid`, `yclid`, `twclid`, `ttclid`, `li_fat_id`, `srsltid` (Google Merchant Center), `epik`, `igshid`, `igsh`, `_kx` (Klaviyo), `mc_cid`, `mc_eid`, `_ga`, `_gl`, `mtm_*` and `pk_*` (Matomo), `_hsenc`, `_hsmi`, `hsa_*` (HubSpot), `cn-reloaded` (Cookie Notice), `usqp` (AMP), `fb_action_ids`, `fb_action_types`, `fb_source`. Not what a page reads to change itself: `ref` and `aff` (affiliate plugins read them on the server and set a cookie), `ao_noptimize`, `age-verified`. A link that mixes them with another parameter is not cached, as before.
  - `purge /page/` takes the copy of its links along with the page (the purge's key already allowed a query string). Google Analytics, the Meta pixel and WooCommerce's attribution read the parameters in the browser and see them as before; a plugin that reads `gclid` on the server does not see it on a page from the cache — as for any visitor of a cached page: such a landing page goes in `cipi cache <app> exclude`.
  - **Migration 5.20.0** writes the maps and the vhost of every app whose cache is on again, tested by nginx before the reload (refused: everything back). The pages already cached stay: a page without a query string keeps its key, and the old copies of tracking links, unreachable now, go with nginx's `inactive` time — an hour at most. Nothing is emptied.

### Added

- **`cipi cache <app> storage memory|disk` — the page cache in memory** ([#561](https://github.com/cipi-sh/cipi/issues/561)). A page read often is in RAM already, the kernel keeps it there, so on a fast disk memory gains little; on a slow or shared one (a small VPS, network storage) every MISS is a write that waits next to MariaDB's, and an empty cache costs thousands of deletions. `storage memory` mounts **a tmpfs of the app's own on the same folder**: the zone, the purge, `cipi-cache-clear` and the WordPress plugin do not change.
  - **One per app**: what one app fills does not stop the others from caching, and the RAM it may take is the size it was given. The tmpfs is the cache's size and a quarter more (32 MB at least) — room for what nginx writes before its cache manager deletes the oldest pages — and the zone gets `min_free`, so the manager makes room before the tmpfs is full (a full one stops the caching: "No space left on device"). A tmpfs takes only the RAM of what it holds.
  - A systemd mount unit, `var-cache-nginx-cipi-<app>.mount`: before nginx, mounted again at boot (empty: a cache may be), `noexec,nosuid,nodev`, `0700` and nginx's user like the folder on disk, `LazyUnmount` so that it goes even while nginx has files open. Never in `/run`, the system's tmpfs.
  - **The RAM**: every cache Cipi keeps in memory — page caches and WordPress object caches together — may take at most a quarter of the server's. A request over it is refused, with the numbers; a server under 2 GB or without swap is said.
  - What was cached on disk is moved aside before the mount (it would stay hidden under it, taking space). `storage disk`, `off` and `cipi app delete` unmount it and remove the unit; a new `size` remounts it, the pages kept.
  - `cipi cache <app> on --storage=memory|disk`; `storage`, `in_memory` and `memory` (the tmpfs, the RAM, the share, what the others take) in `cipi cache <app> --json`; an `IN` column in `cipi cache list`. Disk is the default.
- **`cipi cache <app> object` — the WordPress object cache on Valkey.** For a custom app that runs WordPress: `object on [--memory=64mb]`, `off`, `memory <size>`, `flush`, `[status] [--json]`.
  - **A Valkey of its own** — `cipi-valkey@<app>`, the instance a Laravel app gets — with a new **cache profile**: a memory limit, the keys used least recently evicted when it is reached, nothing saved to disk (an object cache is rebuilt, never restored). WordPress's "Flush cache" empties this app's keys and nobody else's.
  - **`WP_REDIS_*` in wp-config.php**, the constants of the plugin [Redis Object Cache](https://wordpress.org/plugins/redis-cache/): host, port, password, database, timeouts, between two lines Cipi writes and removes — above *That's all, stop editing!*, or right above the line that loads wp-settings.php (Bedrock). Then one step in WordPress: install and activate the plugin, *Settings → Redis → Enable Object Cache*. `object` says which step is left; `ready` in the JSON when WordPress uses it.
  - **wp-config.php is read and written as the app's user**, never as root: written next to the old one under a hidden name nginx never serves (a dotfile, not `.php`), with its mode, checked with `php -l`, renamed over it. A symlink is refused; a file `php -l` refuses is not put in place. A `WP_REDIS_HOST` (port, password, cluster…) WordPress defines itself is refused with its name — it would win over Cipi's lines.
  - **Off**: the lines go, then the instance and its memory — on and off give the file back byte for byte. While the plugin's drop-in is still in wp-content, the lines say `WP_REDIS_DISABLED` instead (the plugin's own switch), so that WordPress does not knock at the server's shared Valkey at every request; `off` again once the drop-in is gone takes the line away.
  - **No password** on a command line, in a log, a notification or an answer: it is in wp-config.php and in the instance's configuration (root:<app> 0640). The status says the port, the memory, the keys, hits, misses, evictions and the share of reads found.
  - `cipi sync`: an app that arrives with its object cache on gets an instance on the new server with the port and the password its wp-config.php names (the file stays as it is) — another port, and the lines follow; none can start, and the lines say `WP_REDIS_DISABLED`. `valkey_sync_keep` never writes a `.env` in a WordPress.
  - A Laravel app is told where its Valkey is (`cipi valkey isolate`); `object off` on it touches nothing.
- **The panel's sudoers already allow `cipi cache *`**: storage and object from the panel and the API with no change; neither has a `--force` to skip a check.

### Changed

- **A clear is immediate.** `cipi cache <app> clear`, the clear after a deploy, the panel and `cipi-cache-clear` no longer delete the pages one by one while the visitors wait: the app's folder is moved aside in one rename — in `/var/cache/nginx/cipi`, which only root writes — an empty one takes its place, and what was moved is deleted afterwards, as nginx's user, at the lowest CPU and disk priority, in a transient systemd unit of its own (not a child of the PHP-FPM worker that asked: a WordPress plugin's request returns at once). The number of pages is still counted and said. A tmpfs is emptied in place. One sweep at a time; what a reboot left is taken by the next one.
- `cipi help cache` and the completion: `storage`, `object`.

## [5.19.2] — 2026-11-28

**The `.env` as it is.** A value followed by blanks or a comment was read with them — and with its quotes: the panel showed `"x"   ` as the value of `KEY="x"   `, and saved it inside new quotes (`KEY="\"x\"   "`). And the whole file can now be read and written as text, with nothing parsed, quoted or moved: what the panel's text editor needs.

### Fixed

- **`cipi app env --json` and `--get` read a value the way Laravel does**: in double quotes, what is between them (`\"` and `\\` taken back); in single quotes, what is between them; a bare value up to a blank followed by `#`, without the blanks around it. What follows a closing quote — blanks, a comment — is not part of the value any more. Before, `MAIL_MAILER=ses   ` was `ses   ` and `MAIL_FROM_ADDRESS="noreply@example.com"   ` was `"noreply@example.com"   `, quotes included: saved from the panel they became `"ses   "` and `"\"noreply@example.com\"   "`.

### Added

- **`cipi app env <app> --raw`**: the `.env` as it is — comments, blank lines, the spaces, the newlines at the end. `--raw --json` gives `{"app": …, "text": …}`.
- **`cipi app env <app> --stdin`**: the whole `.env` from standard input, written byte for byte — no line parsed, quoted, trimmed or reordered. In place, by the app user, 640. Nothing on standard input, more than 64 KB or a NUL byte: refused, the file as it was. `--stdin --json` answers like `--raw --json`. Neither goes with `--show`, `--get`, `--set`, `--unset` or `--order`. The panel's sudoers already allow both (`app env *`).

## [5.19.1] — 2026-11-28

**Backups start on the server; S3 buckets and SFTP servers are added on a par.** `cipi backup configure` no longer asks for "the default bucket": it sets backups up on this server — the local folder and a nightly profile — and then offers to send them to an S3 bucket and/or an SFTP server too. The panel works the same way (cipi/api 1.49.0, cipi/gui 4.11.0). **Every change of where archives go is notified.**

### Changed

- **`cipi backup configure` sets up backups on this server**: the local folder, the temp folder, and the nightly profile `default` — every app and every database, kept here. At a terminal it then asks *Send the backups somewhere else too?* — an S3 bucket, an SFTP server, as many as wanted — and sends the nightly profile there as well. Without a terminal it asks nothing and sets up the defaults (what the panel runs). 5.19.0's flags still work: `--local-only` is the same as nothing, and `--bucket= --key= --secret-stdin …` make the S3 destination named `s3` — with the nightly profile sent there too on a first setup. At a terminal the secret key is no longer shown as it is typed.
- **S3 buckets and SFTP servers are destinations on a par**: each with a name and its own credentials. The bucket that configure used to set is the destination `s3`, edited, tested and removed like any other (`cipi backup destination edit|remove s3`; removal only when no profile uses it) — a server configured before carries on unchanged. A new bucket can be named `s3`. That bucket now uses its own keys from the backup configuration, like the others, instead of the `/root/.aws` profile; nothing is written to `/root/.aws` any more.
- `cipi backup status --json`: no destination is `default` any more.

### Added

- **`--use=<profile>[,<profile>]`** on `cipi backup destination add|edit`: send these profiles there too.
- **A new trigger, `backup_config` (Security)**: every change of where archives go — the setup, a destination added, changed or removed, the encryption key rotated — is notified, with who did it ("the panel" for `www-data`). A panel token that can manage backups can point them at a bucket or a server of its choosing: the owner hears of it.

## [5.19.0] — 2026-11-28

Backups are set up and managed **from the panel too** (cipi/api 1.49.0, cipi/gui 4.11.0, cipi-cli and the PHP SDK): the default bucket or local copies only, S3 buckets and SFTP servers, the encryption key, the retention — next to the profiles and runs it already had. A secret key goes **on standard input**, never on a command line. And `cipi help backup` says it in order.

### Added

- **`cipi backup configure` takes flags** — `--bucket= --key= --secret=|--secret-stdin [--region=] [--endpoint=]`, or `--local-only` — for a script and for the panel; it still asks at a terminal. What is not given keeps its value. **The bucket is reached with the keys before anything is saved**: a wrong key changes nothing (before, the configuration was written first, and a failed test left it there). Without a terminal and without flags it says what to give, instead of stopping at the first question.
- **`--secret-stdin`** for `backup configure` and `backup destination add|edit`: the secret key from the first line of standard input — not in `ps`, the shell's history or a log. From the panel (`www-data`) it is the only way: `--secret=` is refused there.
- **The panel manages destinations**: `backup destination add|edit|remove` for S3 buckets as well as SFTP servers (`--json` answers the destination, never its keys). `backup configure` from the panel cannot set the local or temp folder — root creates the local one and makes it 0700, and a path from the panel could be any directory.
- **`cipi backup key show --raw`**: the key and nothing else, for the panel to show once. Every show is logged and notified (`credentials_show`), with who asked.
- The panel's sudoers: `backup configure *`, `backup destination add|edit|remove *`, `backup key show --raw`, `backup key rotate`, `backup prune [*]`. Still not `backup fetch`.

### Changed

- **`cipi help backup`**: one list of destination commands — list, add, edit, show, test, key, remove — with the flags of an S3 bucket and of an SFTP server under it, and the runs and the key in a list of their own. `cipi backup sftp …` (what cipi/api 1.48 runs) still works and is no longer shown.
- **`cipi self-update policy --verify=on`** says that **signed releases are not available yet** — Cipi releases are not signed at the moment — and points at the delay; nothing changes. `--json` has `signed_releases` (false until a release ships a signer), for the panel.

### Fixed

- **A key or a secret with a line break could add a setting to `/root/.aws/credentials`** (`cipi backup configure`, at the shell): they are now printable characters with no space and no quote, and bucket, region and endpoint are checked as for named destinations.
- **The release signers were miscounted in a file with no key** (`grep -c` printed `0` twice): `--verify=on` then compared a fingerprint with an empty list instead of saying there was none.
- Tests: the vault stand-in of the test suites wrote in place while the same pipeline read it — the intermittent failures of the SFTP checks. It writes next to the file and renames, as the vault does.

## [5.18.0] — 2026-11-27

Zero Trust gets its private side. Cloudflare Tunnel publishes the sites; **Tailscale** and **NetBird** are how the people who run the server reach it — SSH, the panel, the API and the sites on an address only the devices of the network can route to. `cipi zt tailscale …` and `cipi zt netbird …`, next to the Cloudflare commands, which do not change. **The panel does all of it too** (cipi/api 1.48.0, cipi/gui 4.10.0): join and leave a network, the two locks, Tailscale SSH — with the checks that keep a click from locking anyone out.

### Added

- **`cipi zt tailscale enable --auth-key=KEY`** and **`cipi zt netbird enable --setup-key=KEY`** — the server joins a mesh network. The client comes from its vendor's apt repository (`pkgs.tailscale.com` for this Ubuntu's codename, `pkgs.netbird.io`), the mesh interface (`tailscale0`, `wt0`) is let through UFW, and nothing is closed: 22, 80 and 443 stay as they were.
  - The join key is handed to the client in a file only root reads (`--auth-key=file:…`, `--setup-key-file`), never on the client's command line. `--key-file=` reads it from a file of yours; with no key at a terminal, `enable` asks for it.
  - `--hostname=`, `--direct` (the WireGuard port open in UFW — 41641/udp, 51820/udp — for direct connections; without it peers come through hole punching or a relay), `--accept-dns` and `--accept-routes`: **off unless asked**, so the network's DNS and routes do not change how a production server resolves and routes.
  - Tailscale: `--tags=tag:cipi` (a tagged machine's node key does not expire), `--login-server=URL` (**Headscale**, or any other coordination server), `--ssh` (Tailscale SSH). NetBird: `--management-url=URL` (a **self-hosted NetBird**).
  - **One mesh per server.** Both hand out addresses in 100.64.0.0/10 and Tailscale drops what comes from that range outside its own interface: a second one is refused, with the reason. Cloudflare Zero Trust and a mesh work side by side.
  - **A client that was on the server before Cipi is adopted**: `enable` without a key, its settings untouched, and `disable` leaves it installed and connected. What is only given when joining (`--tags`, `--accept-dns`…) is said, not silently dropped. Tailscale's `--reauth` signs a machine in again (an expired node key, a tagged key in place of a personal one).
- **`cipi zt tailscale|netbird lock ssh`** — port 22 closed to the world, open on the mesh. It refuses:
  - unless **the command itself arrives over the mesh** (the way back to the session's address is the mesh interface): that it does is the proof that SSH works there. From the public address, or from a console, it says how to come in;
  - while the mesh is not connected, sshd does not listen on its address, or UFW is not active (a lock that closes nothing is not recorded);
  - (Tailscale) **while the node key can expire**: on that day the server leaves the tailnet, and with port 22 closed the provider's console is the only way in. Disable key expiry for the machine, or join with a tagged key. `--force` skips the session and the key checks.
- **`cipi zt tailscale|netbird lock http`** — 80 and 443 closed to the world: every site, the panel and the API answer on the mesh address only (point their DNS records at it). For a staging or internal server. Refused while an app still renews its certificate over HTTP-01 (`--force` to accept that); the hostnames on a Cloudflare tunnel keep working.
- **`unlock ssh|http`**, and **the locks of the two sides know each other**: `cipi zt ssh unlock`, `cipi zt unlock http` and `cipi zt disable` (Cloudflare's) leave closed what the mesh's lock holds, and the other way round — each says who still holds the port. `cipi firewall allow 22|80|443` is refused under a mesh lock as it is under Cloudflare's, with the command that reopens it; `cipi firewall status --json` gains `zero_trust.by` (`http`, `ssh`: who holds each).
- **`cipi zt tailscale ssh enable|disable`** — Tailscale SSH: tailscaled answers port 22 of the tailnet address and signs people in by the tailnet's SSH policy, no keys on the server. Refused from a session that came over the tailnet (it may end with it) unless `--force`. **NetBird's own SSH server is never turned on**: it takes port 22 of the mesh address away from OpenSSH and signs people in its own way; SSH over NetBird is OpenSSH with the keys of `cipi ssh`, and `cipi zt netbird status` says when someone turned that server on elsewhere.
- **`cipi zt tailscale|netbird status [--json]`** — connected or not and why, the address and name of the server on the network, the network, peers online, the node key's expiry in days, tags, locks, the command to come in, and warnings. **`cipi zt status`** shows the mesh under Cloudflare's lines, and **`cipi zt status --json` gains `mesh`** — what the panel reads.
- **`cipi zt tailscale|netbird disable`** — what its locks closed is reopened first, then its firewall rules go, and last the server leaves the network and the client, its apt source and its key are removed. A session that came over the mesh ends at that last step: the removal ignores the hangup and runs to its end.
- **From the panel** — the API runs the same commands (`zt-manage`, a new ability; the sudoers name each one), and they hold the line themselves when sudo comes from `www-data`:
  - **`--force` is ignored.** A token cannot skip what protects the operator.
  - **`enable --adopt`** takes a client that is already installed and connected, and never asks for a key: what the panel sends when its form has none. With no client connected it stops, and says a key is needed.
  - **`lock ssh` has no session to look at**: the proof that SSH works over the mesh is a login sshd accepted from an address reached over it (`/var/log/auth.log`). No such login yet, a node key that can expire, Tailscale SSH on (its sessions are not in sshd's log): refused, with what to do.
  - **`lock http` and `disable` never cut the panel's own way in.** The API says where its caller comes from (`--via=`): over the mesh, from this server, or through the Cloudflare tunnel, the lock goes ahead; from the public address it is refused — the panel could not reach the server again, not even to unlock. `disable` is refused when the panel comes over the mesh.
  - **Nor the page of whoever is clicking.** A panel that runs on the server it manages (`cipi gui`) calls the API locally, so its API is never cut — but its pages are on 80/443 like every site. It passes the browser's address (`--client=`): on the public address, `lock http` is refused, since the page would close itself; over the mesh, on the server, or with the panel's hostname on the Cloudflare tunnel, it goes ahead.
  - `cipi zt status --json` says it before the click: `mesh.ssh.seen` (the last login over the mesh), `mesh.firewall_active`, `mesh.http01_apps`, and — asked by the panel — `mesh.panel` (`via`, `client` when a browser's address was given, and `blocked.lock_ssh|lock_http|disable` with the reason, or `null`).
  - **`zt-manage` is as strong as `ssh-manage`**: whoever holds it can put the server on a network of their own. A token made with a list of abilities has it only once it is named there; a `--full-access` token has it, as it has every ability.
- **The mesh in the monitor** — a `mesh` check (`monitor_mesh`, urgent): critical when the client is stopped or off the network (a node key that expired, a machine removed from the admin console) or the node key has expired; a warning when the key expires within `days` (14, `cipi monitor set mesh --days=`) or the coordination server cannot be reached. Off while no mesh is on. With port 22 closed it says what that means.
- `cipi help zt` (also `tailscale`, `netbird`, `mesh`), completion.
- **How long a deploy step may run, per app.** Two clocks, in seconds, with a fixed number for every app that says nothing:
  - **`cipi app deploy-config <app> --build-timeout=SECONDS`** — the frontend build: the `node_build` of a Laravel or Octane app, the install and the build of a Node app. 60 to 3600; **1800** unless set.
  - **`cipi app deploy-config <app> --step-timeout=SECONDS`** — every other command of the deploy (Deployer's `default_timeout`): the clone, Composer, the migrations. 60 to 1800; **300** unless set. A migration that needs ten minutes no longer has to be taken out of the deploy.
  - **In `cipi.yml`**: `deploy.build_timeout` and `deploy.step_timeout`, validated, planned (a change only when the file's number is not the app's), applied with the other deploy options, and written by `cipi yml init`.
  - A number out of bounds is refused before anything is written. The default, asked for by its number, is stored as nothing. `--json` and the table of `cipi app deploy-config` show both. The build never gets less than the other steps.
  - **`cipi app deploy-config` takes a Node app**, for what is not an artisan hook: `--keep-releases`, `--build-timeout`, `--step-timeout`, `--predeploy-snapshot` (until now its `keep_releases` could only come from `cipi.yml`). An artisan flag is refused with what the app does take.
  - Migration 5.18.0 writes the app's own number where it has one. The panel and the API: cipi/gui 4.10.0, cipi/api 1.48.0 (`build_timeout`, `step_timeout`); `cipi-cli deploy config set --build-timeout / --step-timeout`.
- **`cipi app create --db=NAME`: a database made with a custom or a Node app.** The WordPress of a custom app needs a database, and getting one took a second command once the app was there. Now the app can be created with it:
  - `--db=wpblog` makes the database `wpblog`, with a user of the same name and a generated password, on `--engine=mariadb|pgsql` or the server's default; `--db` alone names it like the app. **Without the flag a terminal asks** — a name, or nothing for no database — and, with two engines installed, which one. `--no-db` skips the question; the panel and scripts are never asked.
  - It is **linked to the app** (`cipi db list`, `cipi app show`, the panel show it as the app's, and it travels with it in `cipi sync`), exactly as `cipi db create --name=NAME --app=<app>` does afterwards. The summary of `cipi app create` shows its name, user, password, host and port — the password once.
  - Checked **before anything of the app is created**: a name that is not a database name, an engine that is not installed, and a database that is already on the server are refused (`--db` makes one, it does not take one over: `cipi db link` does that).
  - **A Laravel app is created with its own database**, as before — named like the app, in its `.env` — and refuses `--db`, with the command for one more.
- **`cipi sync` without a terminal — what the panel's transfer wizard runs.** Moving apps to another server was a conversation with a terminal: a host to type, a passphrase to type twice, a password when the key was not trusted. Each of those now has a form that asks nothing:
  - **`cipi sync push … --import --auto-passphrase`** — the archive is encrypted with a passphrase **made by the command for that one transfer**: 48 characters, never shown, never stored, handed to the target's import over SSH **on its standard input** (`cipi sync import --passphrase-stdin`) — not as a flag, which is in the target's process list and in the line its sudo writes to `auth.log`. Only with `--import` (nobody would know the passphrase of an archive left for later) and with Cipi 5.18.0+ on the target; a passphrase of your own (`--passphrase=`) works as before and now travels the same way to a 5.18.0 target.
  - **With nobody to ask** (no terminal, or sudo from the panel) `push` prompts for nothing and says what is missing: `--host`, a passphrase. It does not fall back to a password when the target does not trust the key, and an import that fails on the target **fails the push** — the archive nobody can open is removed from the target.
  - **`cipi sync check --host=IP [--port=] [--json]`** — can this server push there? Its sync key accepted, Cipi answering and which version, or the reason: `not-trusted`, `unreachable`, `host-key-changed`, `no-cipi`. Nothing is sent.
  - **`cipi sync pubkey --raw`**, **`cipi sync trust --key=`** without a question (the key must be one `ssh-keygen` reads, on one line), and **`cipi sync untrust --key=`** — the other half that was missing: the server whose key it is no longer signs in as `cipi` here.
  - The host, port and user of a target are checked before `ssh` sees them. The panel's sudoers take `pubkey --raw`, `check`, `trust`, `untrust` and `push` — not `export`, `import` or `list`, which read or leave an archive at a path.
- **A Coming soon page for an app with no repository.** `cipi app create --custom` without Git — the files come later, over SFTP — now answers at its domain with a page of its own until they do: *Coming soon*, the domain, a line of text and a small drawing that blinks. One file with **nothing fetched from anywhere**: no web font (the visitor's system font), no image (inline SVG, the favicon included), no script or stylesheet of another site. In English. Light and dark by the visitor's theme, still for who asked for less motion, not indexed, and with no name on it but the site's — it is what the visitors of whoever runs the server see.
  - It is `coming-soon.html`, **the last choice of the vhost's `index`** (`index index.html index.php coming-soon.html`): nginx serves it only while the folder has neither an `index.html` nor an `index.php`. The site that is uploaded takes its place by being there — WordPress's `index.php` included, which an `index.html` placeholder kept hidden until someone deleted it. Nothing to remove; the file can be deleted, or kept and edited.
  - The summary of `cipi app create` says it is there and how it leaves.

- **The page cache purges some pages, not only all of them.** `cipi cache <app> purge /blog/hello-world/ /category/news/*` deletes those pages — on every domain and alias of the app, http and https, `GET` and `HEAD`, with their `?utm_…` variants — and leaves the rest of the cache warm. A trailing `*` is every page whose path starts so; a full URL (`https://www.example.com/x/`) is that page on that host only, and the host has to be one of the app's. `--json` says how many files went. At most 500 pages at once; `purge` with no page is `clear`, as before.
  - Only the head of each cached file is read — the key nginx writes before the response — so a purge costs the same whatever the size of the zone, and a page whose body quotes another page's key is not taken for it. No `ngx_cache_purge` module: the files are found by that key and deleted as nginx's user, under the app's folder only.
  - **The app's own user can do it too**: `sudo /usr/local/bin/cipi-cache-clear <app> <path>…` — what a WordPress plugin, a deploy recipe or a Laravel listener calls when some content changes. Each target is checked before anything is deleted; the user may purge its own app only. The sudoers rule (`cipi-cache-clear <app> *`) is in every new app, and migration 5.18.0 adds it to the existing ones.
  - The **WordPress plugin** [cipi-sh/cache-wp](https://github.com/cipi-sh/cache-wp) purges the pages a change touches — the post, its archives, the home page, the feeds — on publish, update, delete, comment, menu and theme changes. The **PHP package** [cipi-sh/cache-php](https://github.com/cipi-sh/cache-php) does the same from any PHP app, with a Laravel integration.
  - A page is found by its own key: nginx writes `KEY: <scheme><method><host><uri>` at the top of each cached file, and that line is what is matched — not a guess of the file's name.
- **Backups to SFTP**: a server reached over SSH is a backup destination next to `local` and the S3 ones — a VPS with a user of its own for backups, a [Hetzner Storage Box](https://www.hetzner.com/storage/storage-box/) (port 23), a NAS.
  - `cipi backup destination add box --type=sftp --host=u1234.your-storagebox.de --port=23 --user=u1234 [--path=cipi]` keeps the address and makes **a key of its own for that destination** (`/etc/cipi/backup-keys/<name>`, root only), printing its public half and how to install it: `authorized_keys` on a server of yours, `ssh-copy-id -p 23 -s …` for a Storage Box. No password is asked for or stored. `cipi backup destination test box` writes and removes a file there; `destination key box [--raw]` prints the key again; `edit --new-key` makes a new one.
  - A profile names it like any other destination (`--dest=local,box`, `destinations: [box]` in cipi.yml): runs go to `<folder>/cipi/<profile>/<timestamp>/`, the layout of a bucket, and are pruned, listed, verified and fetched the same way.
  - Only SFTP is asked of the remote — no shell, no rsync — so a chrooted `internal-sftp` account works. The host key is pinned on first use in `/etc/cipi/backup-keys/known_hosts`; every connection is `BatchMode` with that key only.
  - From the panel, the API, cipi-cli and the SDK too. An SFTP destination carries no secret, so the panel may add, edit and remove one (`backup destination add|edit <name> --type=sftp …`, `key`, `remove` in the panel's sudoers); an S3 destination is still added at the shell — the CLI refuses one asked for by the panel.
- **Safer self-updates, off unless turned on** (`cipi self-update policy`). Every server installs what is on GitHub every night, as before; two safeguards can now be added, alone or together, so that an account that is taken over cannot reach every server within a day:
  - **`--verify=on` — a signed release only.** A release is installed only when its annotated tag `v<version>` points at the commit downloaded and is signed (SSH signature, `git verify-tag`) by a key of `/etc/cipi/release-signers`. That list is the server's own: a release cannot vouch for itself, it can only replace the list after it has been verified with the old one. The first trust is explicit — the keys shipped with the release are offered with their fingerprints, to compare with the ones published on cipi.sh (`--fingerprint=SHA256:…` without a terminal). A release that fails is not installed; the reason is logged and notified (`self_update`). A commit pushed on top of the signed tag is refused too: what is installed is what was signed. So is a signed release **older** than the one installed — a branch pointed back at an old release with a known flaw is not a downgrade path. Maintainers sign with `scripts/sign-release.sh`.
  - **`--delay=12h` — wait before installing.** A new commit is installed only once this server has seen it for that long (hours or days, a week at most; `--delay=on` is 12 hours). The clock is the server's — a commit date can be forged — and a branch that moves (a fix, a revert) starts a new wait. The version already running is not held: until the first update made by this version records which commit is installed, a commit of the same version is taken as the one installed. While a delay is on, an hourly check (`/etc/cron.d/cipi-selfupdate-delay`) installs a held release when it is due instead of waiting for the night. `cipi self-update --now` installs at once — the signature is still checked.
  - `cipi self-update policy [--json]` shows both, the trusted keys, what is waiting and why the last update was held. From the panel (the server's Updates tab), the API (`GET|PUT /api/self-update/policy`), cipi-cli and the SDK too.
### Fixed

- **A custom app created from the panel without a document root stopped at once** — *Stopped unexpectedly at common.sh in read_input() (exit 1): read -r input* after the line *Document root, inside ~/htdocs*. The panel sends no `--docroot` for an app served from `htdocs` itself, and `cipi app create` asked for one anyway, with no terminal to answer. It is asked on a terminal only now, as the repository and the database already were.
  - **`read_input` with nothing to read** (the panel, a cron, a pipe that ended): a question with a default takes the default, as Enter would; one without stops with *No answer to "…": there is no terminal to ask — give it as an option of the command*, instead of the shell's crash.

- **A deploy stopped while building the frontend — "exceeded the timeout of 300 seconds" — some days and not others.** Deployer stops any command after `default_timeout`, 300 seconds, and the asset build of a Laravel app (`node_build`, usually `npm ci && npm run build` as one command) is the step of a deploy that comes close to it: on a small server, or on a day when a backup or another deploy is running next to it, it went over, and the deploy failed at `task cipi:node_build` with `The command "… /.deployer/node-build.sh /home/<app>/releases/N" exceeded the timeout of 300 seconds`. **The build now has a limit of its own: 30 minutes.**
  - Laravel and Octane apps: `cipi:node_build`. Node apps: `node:install` (`npm ci`, `pnpm install`, `yarn install`, `bun install`) and `node:build`, which were on the same 300 seconds each.
  - **Every other step keeps Deployer's 300 seconds** — the clone, Composer, the migrations, the switch: a step that hangs is still stopped soon, and the limit is back in place as soon as the build ends, also when it fails.
  - In `deploy.php` it is one number, `set('cipi_build_timeout', 1800)` — the app's own where it has one (below) — and the build commands run through `cipi_build_run()`, which raises `default_timeout` for that command only. No named argument (`timeout:`), so the file still parses under PHP 7.4 on a server that kept Deployer 7. A `default_timeout` someone turned off or made longer in a recipe of their own is never shortened.
  - **The apps that exist get it with the update**: migration 5.18.0 appends the block to each `deploy.php` (`deployer_build_timeout_ensure_hook`) — the build task defined again, with the limit; nothing that was in the file is rewritten. The next deploy is the first one with 30 minutes. A `deploy.php` whose build task is not the one Cipi wrote is left as it is and named, with the command that writes the recipe again; `cipi sync` gives the block to the apps it restores.
  - **`cipi deploy` says it in plain words** when a step is stopped on that clock, right under `Deploy failed`: which step it was and for how long it ran — and, for a build in a `deploy.php` that does not have the 30 minutes, the command that gives them to it. Until now the reason was one line inside a PHP exception.
  - A deploy started from the panel had a second ceiling — ten minutes for the whole job, in the API. cipi/api 1.48.0 gives a deploy two hours.

- **UFW rules numbered below ten were never removed by `cipi zt unlock http`, `cipi zt disable` and the nightly refresh of Cloudflare's ranges.** `ufw status numbered` pads the number (`[ 1]`), so it was not the first field the code read: the Cloudflare-only rules UFW had numbered 1 to 9 stayed after the lock was gone. The number is now read from the line itself.
- **A custom app with a document root other than `htdocs` answered 404 until its first upload.** The placeholder was written to `~/htdocs/index.html` whatever `--docroot` said, and the folder nginx serves (`~/htdocs/www`, `~/htdocs/public`) was not even created. The page is now written in the document root, which is created with it.
- **`cipi app create --docroot=` takes a folder name and nothing else.** The value became nginx's `root` as it was typed: `--docroot=/www/` gave `htdocs//www/`, and `..` was not refused. It is now cleaned (`/www/` is `www`; `/` and `.` are `htdocs` itself) and checked — letters, digits, dots, dashes and underscores, folders separated by `/`, no `..` and no hidden folder — before anything is created. What the panel's API already accepted is accepted.
- **The pre-deploy snapshot of a Node app did nothing.** `deploy.predeploy_snapshot` in `cipi.yml` — and now `cipi app deploy-config <app> --predeploy-snapshot` — was accepted for a Node app, and the deploy then skipped the dump: a Node app is a custom app, and has no database named after it. It now dumps **the databases linked to the app** (`cipi app create --db=`, `cipi db create --app=`, `cipi db link`), one file each, to `/var/log/cipi/backups/<engine>_<database>_predeploy_<date>.sql.gz`. With none linked the deploy says so, with the command that links one, and goes on; `cipi deploy <app> --snapshot-required` stops there instead. A failed deploy names the database in its restore line (`cipi db restore <database> <file>`). Laravel apps (their own database) and custom apps without a release recipe (no snapshot) are as before.

### Changed

- The notifications `zt_enable`, `zt_disable`, `zt_lock_http` and `zt_lock_ssh` are sent for the mesh too; their names in `cipi notification` say so. A channel that takes them takes both sides'.

### Notes

- Migration 5.18.0 touches `deploy.php` and nothing else (the build's time limit, above): nothing restarts, nothing is deployed. Of the mesh, nothing is installed or changed until `enable`: `setup.sh` and `cipi self-update` never call it.
- **Who reaches what is the network's own policy**, not UFW's: the mesh interface is allowed as a whole, as Tailscale's own guide does (its client accepts its interface before UFW is asked). Write the tailnet's access rules, or NetBird's policies, so that the people who run the server reach tcp 22, 80 and 443 of it, and nobody else does.
- A database or Valkey from a laptop over the mesh: an SSH tunnel (TablePlus and DBeaver call it "over SSH") — the ports stay on localhost. There is no `tcp add` for the mesh.
- Cloudflare's side stays read-only in the panel: `cipi zt status` only, as before. Tunnels, hostnames, Access and their locks are still the server's shell.
- **Tailscale and NetBird themselves are not on the machine the release was prepared on.** `tests/verify-5.18.0.sh` runs every command, from the shell and as the panel, against stubs of `tailscale`, `netbird`, `ufw`, `ip`, `systemctl` and `apt-get` that keep a state and answer as the vendors' documentation says (`tailscale status --json`, NetBird's text `netbird status`); the flags of `tailscale up` and `netbird up` are the documented ones. On a first real server: `cipi zt tailscale enable --auth-key=…`, then `cipi zt tailscale status`, before any lock.
- The panel's side: cipi/api 1.48.0 and cipi/gui 4.10.0.
- **Custom apps created before**: nothing changes. An SFTP-only app keeps the `index.html` it was given; its vhost gets the new `index` line the next time it is written, which changes nothing where there is no `coming-soon.html`.

---

## [5.17.0] — 2026-11-26

Four reports, fixed: a deploy that ran its migrations and `optimize` twice, a logrotate warning in `cipi pending` that its own hint could not clear, deploy notifications with "Branch: ?", and an Octane app told to `upgrade` towards a PHP it could not reach. And what was asked for next to them: a page cache in nginx per app (`cipi cache`), an Octane app's PHP chosen by its number, the time zone and the server's name in notifications, and — in the panel (cipi/api 1.47.0, cipi/gui 4.9.0) — Octane, the page cache and Valkey per app.

### Fixed

- **Every deploy ran `artisan:storage:link`, `artisan:optimize` and `artisan:migrate` twice.** `recipe/laravel.php` runs the three after `deploy:vendors` in its own `deploy` task, and Cipi's hooks run the same three right before it. The deploy log showed it:

  ```
  task artisan:storage:link
  task artisan:migrate
  task artisan:optimize
  task artisan:storage:link
  task artisan:optimize
  task artisan:migrate
  ```

  Worse than the wasted seconds: **a step turned off with `cipi app deploy-config` still ran once**, from the recipe — `--no-migrate` did not stop a deploy from migrating. The `deploy` task is Cipi's own from here (`lib/deployer/flow.php`, appended to each recipe like the audit hooks): `deploy:prepare`, `deploy:vendors`, `deploy:publish` — and `artisan:reload` where the recipe has it (Deployer 8). After the vendors only the hooks run, each as the app's deploy-config says. Checked with Deployer 8.0.5's own `dep tree deploy`: one of each; with migrate off, none.
  - The migration appends the flow to the `deploy.php` of every Laravel and Octane app. **An app with a step off in its deploy-config is named**: from its next deploy that step is really skipped.
  - A `deploy.php` that defines its own `deploy` task, or whose three hooks are not where Cipi writes them (edited by hand), is left as it is and named — taking the recipe's steps away from it could leave it without a migration at all.
- **`cipi pending`: "logrotate reports a problem with a Cipi rule: error: skipping "/var/log/auth.log" because parent directory has insecure permissions"**, on servers whose image has rsyslog (there `/var/log` is `root:syslog 0775`) — and `cipi app fix-permissions`, the command the warning named, changed nothing. logrotate, as root, refuses a log in a directory a group other than root can write unless the rule says who to rotate as (`su`). Ubuntu's `/etc/logrotate.conf` says it for every rule it includes (`su root adm`), so the nightly run rotated `auth.log`, `fail2ban.log` and `ufw.log` all along; but `cipi pending` reads Cipi's rules on their own (`logrotate -d /etc/logrotate.d/cipi-*`), where that line is not, and called them skipped. Cipi's rules now say it themselves:
  - `setup.sh` and `cipi api` write `su root adm` in every block that names a log directly in `/var/log` (`cipi-security-logs`, `cipi-queue.log` in `cipi-app-logs`, `cipi-api-maintain`, `cipi-api-update`);
  - the migration adds the line to the rules of an existing server (`logrotate_cipi_su`), block by block: one that has a `su` line keeps it, the per-app rules and nginx's logs are not touched;
  - `cipi app fix-permissions` does the same, with or without apps, so the hint of `cipi pending` is true. A server whose `logrotate.conf` had lost its own `su` line gets those logs rotated for real.
- **Deploy notifications of a Git push said "Branch: ?"** and had no commit. The webhook deploy asked the release's `.git` for both, and a release made by Deployer 7 or 8 is an archive of the commit: there is no `.git` in it. The branch is now the one of the recipe (what Deployer deploys), in the notification and in the deploy log (`branch=main`); the commit is read from the release's `REVISION` in Deployer's mirror of the repository (`~/.dep/repo`) — `Commit: 3f2a91c — Fix the cart total`, author and date. `cipi deploy` reads the commit the same way: its notifications had lost those lines too.
- **An Octane app on two PHP versions was told to run `cipi frankenphp upgrade`, which did nothing.** "gameportal is on PHP 8.5, but Octane answers on PHP 8.6.0": the app's FrankenPHP build — the one Octane downloaded before it was pinned — carries the PHP of the newest FrankenPHP release, and `upgrade` stays on the app's own PHP, for which no build was on the server. `cipi pending`, `cipi frankenphp status` and `cipi php` now say what runs on which PHP (requests on the build's, Composer, artisan, cron and the workers on the app's) and name the command that settles it, with the version: `cipi frankenphp php gameportal 8.6` — or back to 8.5 when a build on it is on the server.
- **The PAM, cron and deploy-webhook notifications gave a time without its zone** ("at 2026-11-26 15:03:49"). Every notification now says it: `15:03:49 UTC`.

### Added

- **`cipi cache` — a page cache in nginx, per app.** OPcache, which every PHP on the server has on, keeps the compiled code: PHP still runs for every request, boots the framework, asks the database, builds the page. This is the other cache: nginx keeps the page and answers the next visitors with it, without starting PHP. Made for WordPress and the sites whose pages are the same for everyone who is not signed in — a page in a millisecond instead of a few hundred, and a small server that holds a traffic peak.
  - `cipi cache <app> on [--ttl=10m] [--size=256m]`, `off`, `ttl <time>` (`30s`, `10m`, `1h`, `7d`), `size <size>`, `clear`, `exclude`, `status [--json]`; `cipi cache [list] [--json]` for every app. One zone per app — `fastcgi_cache` for PHP-FPM (Laravel, WordPress, any PHP app), `proxy_cache` for Octane — in `/var/cache/nginx/cipi/<app>`; not for Node apps. Off unless turned on. Tested with `nginx -t` before nginx reloads; refused, the settings and the vhost go back.
  - **Never cached** — each rule fails towards "slower", never towards a private page shown to someone else: anything but GET and HEAD; a request with a login or session cookie (WordPress, WooCommerce and its cart, `PHPSESSID`, Laravel's `<app>_session`); an `Authorization` header; `/wp-admin`, `wp-login.php`, `wp-cron.php`, `xmlrpc.php`, `/wp-json`, cipi/agent's routes; a query string, unless made of tracking parameters only (`utm_*`, `fbclid`, `gclid`…); a response that sets a cookie or says `Cache-Control: private`, `no-cache` or `no-store`. **The app's headers are respected** (no `fastcgi_ignore_headers`): what WordPress and WooCommerce mark private stays private, and a Laravel app — which marks every response `no-cache, private` — caches only what it marks public itself (`cache.headers`).
  - **Paths of its own an app keeps out** — `cipi cache <app> exclude add '/cart*' '/feed'`, `exclude remove <path>…` (`--all` for none), `exclude set a,b`, `exclude [--json]`, and `on --exclude=a,b` with the rest. For the page that is different for each visitor with no cookie or header saying so, a feed, a page with a counter. `*` is anything, slashes included; without it, the path itself (with or without its last slash, whatever its query string); case does not count. A path is letters, digits, `. _ ~ % - /` and `*`, 128 characters and 50 paths at most — nothing nginx or a regular expression could read as its own; `/*` is refused (that is `off`). Each app has a map of its own (`$cipi_cache_skip_<app>`, next to its zone in `conf.d`) named in both `*_cache_bypass` and `*_no_cache`; with the cache off the list is kept for when it is turned on. `exclude` and `exclude_max` in `status --json`.
  - The time to live is for pages that say nothing; a response with its own `max-age` is kept that long. An expired page is served once more while nginx fetches the new one, and the cached copy keeps answering when PHP is down. `X-Cache-Status` in the response: `HIT`, `MISS`, `BYPASS`, `EXPIRED`, `STALE`.
  - **Emptied after every successful deploy and rollback** — `cipi deploy`, the Git webhook, the panel — before Cloudflare's purge when that is on, and said in the deploy notification (`--no-deploy-clear` to keep the pages). For everything else — a Deployer recipe of your own, a CI job, WordPress when a post is published — the app's own user may empty its cache: `sudo /usr/local/bin/cipi-cache-clear <app>` (a rule `cipi cache <app> on` adds to the app's sudoers; the helper takes the app's name and nothing else, and deletes as nginx's user, following no symlink).
  - Trigger `app_cache`; `page_cache` in `apps-public.json`; removed with the app.
- **`cipi frankenphp php <app> [<X.Y>]` — an Octane app's PHP, by its number.** An Octane app runs two PHP: the one inside its FrankenPHP build answers the requests, the server's `php<X.Y>` runs Composer, artisan, cron and the workers. `cipi frankenphp php shop 8.6` puts both on 8.6: the build that carries it is looked for first — on the server, then in the release GitHub publishes — and **nothing changes when there is none** (a FrankenPHP release carries one PHP; the message says which, and how to import a build of your own); then Octane moves to it — restart, check, and back to its build when it does not answer — and the rest moves the way `cipi app edit --php` moves it. Without a version: what the app runs, and the PHP versions the builds on the server can give it (`--json`: `php`, `octane_php`, `available_php`, `fix`).
  - **`cipi app edit <octane app> --php=X.Y` does the same**, and so does the panel's PHP selector: until now it moved everything but Octane and left a warning. `--force` moves the rest alone, as before.
  - `cipi frankenphp restart <app>`: Octane restarted on its pinned build, and checked.
  - `cipi frankenphp status --json`: `available_php` and `fix` (`command`, `why`) per app.
- **`cipi notification timezone [<Area/City>|server]`** — the zone the `Time:` of a notification is written in. A cloud image is on UTC, and so were the notifications: `cipi notification timezone Europe/Rome` makes them read `16:03:49 CET`, and changes nothing else — not the server's clock, cron or the logs. One function writes the time of every notification (`notify_now`), the helpers' included.
- **`cipi notification server-name [<name>|--clear]`** — the name the server goes by in notifications. The provider calls the machine `vmi12334`, the panel calls it `production`: with `cipi notification server-name production` a subject reads "Cipi deploy succeeded: shop (production)" and a body "Server: production (vmi12334)". The webhook payload keeps `server` (the hostname) and gains `server_name`. The panel offers to set it to the name it knows the server by.
- `cipi notification status --json`: `settings` (`timezone`, `server_timezone`, `server_name`, `hostname`, `now`).
- **The panel's sudoers** allow `cache`, `valkey list --json`, `valkey isolate|share|restart`, `valkey flush-shared --yes` (never `--force`: it refuses while an app still uses the shared instance), `frankenphp php`, `frankenphp restart`, `notification timezone`, `notification server-name`. Valkey per app (5.9.0) had no way in from the panel.

### Notes

- One migration, which restarts and deploys nothing: logrotate's rules and each app's `deploy.php`. The page cache, the notification time zone and the server's name are off until someone sets them.
- **If an app relied on a step that was off in its deploy-config but ran anyway** (`--no-migrate` with migrations in every release), turn it back on: `cipi app deploy-config <app> --migrate`. The migration names these apps.
- logrotate itself is not on the machine the release was prepared on: `logrotate_cipi_su` was checked against logrotate 3.21.0's source (the directory check is skipped for a rule with `su`; a `su` line of `logrotate.conf` reaches every rule it includes) and against the rules of 5.16.0, not by a run of logrotate. On a server: `logrotate -d /etc/logrotate.d/cipi-* 2>&1 | grep -c '^error'` is 0 after the update. The page cache's directives were not run through an nginx either — `cipi cache <app> on` itself runs `nginx -t` and takes everything back when nginx refuses.
- The panel's side: cipi/api 1.47.0 and cipi/gui 4.9.0.

---

## [5.16.0] — 2026-11-26

Cloudflare Tunnel grows from "a site behind Access" into the way a server is reached: Access on chosen paths and for chosen people, service tokens for the machines, databases and Valkey from a laptop with their ports closed, SSH with certificates instead of keys, previews of a branch on their own hostname, the same tunnel on more servers, and a single command that leaves no inbound port open. The monitor says when the tunnel goes down. The panel (cipi/gui 4.8.0) adds connectors for Cloudflare, DigitalOcean, AWS, Hetzner, Google Cloud, Azure, OVHcloud, Vultr, Akamai (Linode) and Scaleway, and passkeys.

### Added

- **Access on some paths, for some people** — `cipi zt access enable <app> --path=/admin,/horizon --allow=me@example.com,@example.com`. `--path=` puts Access in front of those paths only (Filament, Horizon, Pulse, Telescope behind single sign-on, the rest of the site public); `--allow=` replaces "anyone who signs in with the identity provider" with emails and `@domains`; `--allow=none` lets service tokens alone through. Running `access enable` again updates the application, keeping what was not given (`--path=` empty or `--allow=all` clears). The `/cipi/webhook` Bypass is created only when Access covers that path. `--gui` and `--api` take the same options.
- **The API on the tunnel** — `cipi zt hostname add --api`, `cipi zt access enable --api --allow=none`.
- **Service tokens** — `cipi zt service-token create <name> --for=<app>|gui|api [--duration=8760h] [--json]`, `list`, `revoke`. Cipi creates the token and a Service Auth policy on the target's Access application, and prints `CF-Access-Client-Id` and `CF-Access-Client-Secret` once. For CI deploys, monitors, and the panel calling a server's API behind Access (cipi/gui 4.8.0: Connections → the server → Cloudflare Access). Re-creating a target's Access application keeps its tokens' policies.
- **Databases and Valkey through the tunnel** — `cipi zt tcp add mysql|mariadb|pgsql|redis|valkey|<port> --hostname=db.example.com [--allow=…]`, `remove`, `list`. A hostname that reaches `127.0.0.1:<port>`, always behind Access (nothing is published if Access cannot be created); on the laptop `cloudflared access tcp --hostname db.example.com --url 127.0.0.1:13306`, then TablePlus or DBeaver on that address. The port stays closed on the server.
- **SSH with short-lived certificates** — `cipi zt ssh cert enable --principals=andrea,mario [--user=cipi]`, `disable`, `status`. sshd trusts the CA of the SSH Access application (`TrustedUserCAKeys`) and accepts, for each Unix user, the principals listed for it (`AuthorizedPrincipalsFile`): the part of the email before the @, which Cloudflare signs at every sign-in. `sshd -t` checks the drop-in first; keys in `authorized_keys` keep working. `cipi zt ssh enable` takes `--allow=` too.
- **`cipi zt lockdown`** — every app, the panel and the API on the tunnel, then 80/443 closed and, when SSH runs through the tunnel, port 22: no inbound port left, the shape of a server behind NAT with no port forwarding. It stops at the first step that fails, and it keeps refusing to close port 80 while a certificate still renews over HTTP-01 (`--force` to accept that).
- **Previews of a branch** — `cipi zt preview create <app> --branch=feature/login [--hostname=] [--allow=] [--public] [--no-deploy]`, `list`, `remove`. An app of its own (same repository and PHP, its own database and `.env`, environment `preview`) on `feature-login-shop.example.com` — one level below the zone, so Cloudflare's Universal certificate covers it — through the tunnel, behind Access unless `--public`, deployed once. `remove` deletes the app, its database and its hostname.
- **Replicas** — `cipi zt replica export` prints a bundle (the tunnel's credentials and routes: a secret) that `cipi zt replica join` runs on another server with the same apps; Cloudflare then sends requests to either one. Move a server without touching DNS (the records point at the tunnel), then `cipi zt replica leave` on the old one: it stops the connector and keeps the tunnel, the DNS and Access. `cipi zt replica list` shows the connectors and which one is this server. `cipi zt disable` now refuses on a replica, or while other servers run the tunnel (`--delete-tunnel` to delete it for everyone).
- **Cloudflare's cache** — `cipi zt purge <app> [--everything]` purges the app's hostnames (purge by hostname is on every plan), and `--on-deploy=on` does it after every successful deploy, `cipi deploy` and the webhook alike; the deploy notification says how it went.
- **The tunnel in the monitor** — a `tunnel` check (`monitor_tunnel`, urgent): critical when cloudflared stops or Cloudflare sees the tunnel down or inactive, a warning when it is degraded, recovery and reminders like every check. Off while Zero Trust is. With 80/443 closed it is the one outage a server can still report: notifications go out, not through the tunnel.
- **`cipi zt status --json`** — the tunnel (running, Cloudflare's status, connectors and which one is this server), the locks, every hostname with its Access paths, allowed people, service tokens, preview and purge setting, the panel and the API, SSH and its certificates, TCP services, service tokens, previews and what is not on the tunnel yet. The panel's sudoers already allowed `cipi zt status *`.

### Notes

- No migration. Tokens made for 5.15 keep working; the new commands name the permission they miss: Access: Service Tokens (Edit) for service tokens, Access: SSH Auditing (Edit) for certificates, Zone: Cache Purge for purges.
- The panel's side: cipi/api 1.46.0 (`GET /api/zero-trust`) and cipi/gui 4.8.0 (Zero Trust in the Firewall tab, read-only; connectors; passkeys). Cloudflare DNS from the panel is the panel's own: its token is saved in the panel, not on the servers.

---

## [5.15.0] — 2026-11-25

Each notification channel takes only what it is given: one channel for everything, one for the alarms, one for the deploys. The visitor's address behind Cloudflare is turned on from the panel's Firewall tab. And a server switched to MySQL no longer lists the client's warning about passwords as one of its databases — the root password of MySQL and MariaDB is no longer on any command line at all.

### Added

- **`cipi notification events` — what each channel takes.** Until now every trigger that was on reached every channel that was on. A channel now takes everything (as before, and the default) or only its `events`, a list of selectors any of which lets a trigger through:
  - a **category** of the catalog, as an id: `security`, `deploy`, `backup`, `monitor`, `health`, `ssl`, `database`, `basic-auth`, `ssh-keys`, `cipi-yml`… (`cipi notification events --json` lists them);
  - a single **trigger**: `backup_fail`, `deploy_success`…;
  - **`urgent`**: failures and security events — a failed deploy, backup, cron run or cipi.yml, a healthcheck down, a service or a worker stopped, the disk or an app's limit filling up, 5xx spikes, a read-only filesystem, an SSH login, sudo, su, malware or drift found, CrowdSec's rescue. The same triggers ntfy and Pushover raise in priority, which now read the one list.

  `cipi notification events <channel> security,deploy` sets it, `… urgent` for the alarms alone, `… all` back to everything; `cipi notification events` shows every channel (`--json` with the categories). `add` and `update` take `--events=` too, checked before the channel is saved: a typo changes nothing and is named. SMTP is a channel like the others (`cipi notification events smtp deploy`), and reconfiguring SMTP or editing a channel keeps what it takes. The triggers on and off (`cipi notification triggers`) still come first: a trigger that is off reaches no channel. A notification without a trigger (`cipi monitor test`) and `cipi notification test` reach every channel.
  `cipi notification status --json` gives each channel its `events` (`null`: everything) and lists the `categories` and the `selectors`; `cipi notification triggers --json` gives each trigger its `category_id`.
- **The visitor's address behind Cloudflare, from the panel** (cipi/gui 4.7.0, cipi/api 1.45.0): `cipi nginx real-ip` was a terminal command. `cipi firewall status --json` now carries `real_ip` — on or off, who keeps it (`real-ip`, `zero-trust`, `both`, or `other`: a configuration Cipi did not write), the ranges trusted and when they were fetched, `can_disable` (on, and kept by this setting alone) and `bans_active` (fail2ban or CrowdSec runs, which `off` warns of) — and the panel's sudoers allow `nginx real-ip status --json`, `nginx real-ip cloudflare`, `nginx real-ip refresh` and `nginx real-ip off --yes`, each spelled out, nothing after them. `cipi nginx real-ip status --json` reads the same function.

### Fixed

- **A server switched to MySQL listed "mysql: [Warning] Using a password on the command line interface can be insecure." as a database** — in `cipi db list` and in the panel's Databases page, with a Backup, a Restore and a New password next to it. MySQL's client (`cipi db switch mysql`) says so on stderr every time it is given `-p<password>`; MariaDB's does not. `cipi db list` read the client's stderr together with its rows (to show the error when the query fails), so the warning was one more row. Two fixes:
  - **the root password is no longer on any command line**: every `mysql`, `mariadb` and `mysqldump` Cipi runs as root — the list, the dumps and backups, a restore, `cipi db create|delete|password`, `cipi db switch`, `cipi reset db-password` — gets it in an option file read from a pipe (`--defaults-extra-file=<(…)`, `db_mysql_as_root` in `lib/common.sh`), never as `-p…`. On the command line it was in the process list — readable by every user of the server, each app's included — until the client got round to overwriting it, which is exactly what MySQL warns about; nothing touches the disk, so nothing is left behind either;
  - `cipi db list` keeps the client's stderr apart from the rows, for PostgreSQL too (which warns at connection time about a collation version mismatch after a glibc upgrade): a failed query still says why, a warning is never a database.
- **The PAM, cron and deploy-webhook helpers reached SMTP alone.** `cipi-auth-notify` (SSH login, sudo, su), `cipi-cron-notify` (`cron_fail`) and `cipi-app-notify` (a deploy through the webhook, its success or failure) predate the other channels and sent email only: Slack, Telegram, ntfy and the rest never heard of an SSH login. They now send through every channel that takes the trigger — `cipi-auth-notify` in the background, as before, so that a login never waits on a webhook — and run with alert channels and no SMTP at all.

### Notes

- No migration: `cipi self-update` installs the helpers and rewrites the panel's sudoers, as it does at every update. A channel without `events` takes everything, so nothing changes until you choose.
- The panel's side: cipi/api 1.45.0 (`events` on a channel, `PUT|DELETE /api/firewall/real-ip`, `POST /api/firewall/real-ip/refresh`) and cipi/gui 4.7.0. An older API refuses `events` instead of ignoring it.

---

## [5.14.0] — 2026-11-25

The firewall from the panel. A server's Firewall tab (cipi/gui 4.6.0, cipi/api 1.44.0) shows UFW, fail2ban and CrowdSec together and changes what is safe to change from a browser: ports, blocked addresses, the fail2ban threshold, bans, CrowdSec and its allowlist. What keeps the server reachable stays out of its reach. The same panel release lets an admin require two-factor authentication for every account; `cipi compliance` reads that policy. And the optional packages grow from four entries to twenty — Browsershot's libraries among them, and the security scanners [Hackly](https://github.com/andreapollastri/hackly) runs, seven of them pinned upstream releases — which the panel can now install and remove.

### Added

- **`cipi firewall status [--json]`** — everything in one read:
  - UFW: active or not, the default policies, and every rule as ufw keeps it (the `### tuple ###` lines of `/etc/ufw/user.rules` and `user6.rules`, comments decoded), an IPv4 rule and its IPv6 twin as one (`family`: `both`, `v4`, `v6`). Each rule says what it is (`kind`: `port` for what `allow`/`deny` make, `block` for what `block` makes, `other` for the rest), which Cipi feature owns it (`managed_by`, from its comment: `zero-trust`, `metrics`, `crowdsec`), whether it keeps a protected port open (`protected`), and so whether the panel may remove it (`removable`).
  - `protected_ports`: the ports sshd listens on (`sshd -T`, 22 when unreadable), 80 and 443. `zero_trust`: the HTTP and SSH locks.
  - fail2ban: the threshold (saved and live, and `attempts_pending` when they differ), find and ban times, every jail with its banned addresses.
  - CrowdSec: engine, bouncer, rescue listener, the operator's allowlist, the decisions, free RAM, and `enable_blockers` — what would stop `cipi crowdsec enable` (its RAM and real_ip checks), so the panel can say so before trying.
  - Without `--json`, a summary; `cipi firewall list --json` and `cipi firewall attempts --json` give their parts.
- **`cipi firewall remove <port> [--from=] [--proto=tcp|udp|any] [--deny]`** — drops what `allow` (or `deny`) made. Before, a port opened with `allow` could only be "closed" with `deny`, which UFW never reached (below).
- **`cipi firewall block <ip|cidr>` / `unblock`** — every port refused to an address, ahead of every allow: a scanner, an abuser, a range. Lasts until unblocked, unlike a fail2ban or CrowdSec ban.
- `cipi firewall allow` takes `--proto=udp` and port ranges (`8000:8100`); the port and `--from` are validated (1–65535, an IPv4/IPv6 address or CIDR) before anything reaches ufw.
- **`cipi crowdsec enable --allow=<ip|cidr>`** — allowlists that address too. The panel passes its own: the server never bans the panel that manages it.
- **The panel's whitelist** (`/etc/sudoers.d/cipi-api`) allows `firewall status --json`, `firewall allow|remove|block|unblock|attempts`, `ban unban`, `crowdsec enable`, `crowdsec disable --force` (`--force` there only skips the question), `crowdsec allow|unallow`. Not `firewall deny` (the panel opens ports and blocks addresses; it does not deny ports), not `crowdsec rescue` (break-glass belongs at the server) or `refresh`.
- **`cipi compliance`, control `gui_2fa`, reads the panel's 2FA policy** (cipi/gui 4.6.0, Team → Two-factor authentication): required and everyone enrolled → pass; required with accounts still to enrol → warn, naming them (the panel takes them to the setup at their next request); not required and accounts without 2FA → fail, as before, now saying where to require it.

- **Seven new optional packages** (`cipi package list`), on the same rule as the first four — stateless, from Ubuntu's repositories, a real Laravel or PHP package behind each:

  | Entry | apt | For |
  | --- | --- | --- |
  | `browsershot` | the shared libraries and fonts Chrome needs (`libnss3`, `libgbm1`, `libasound2t64`, `fonts-liberation`, `fonts-noto-color-emoji`, …) | spatie/browsershot, spatie/laravel-pdf. Chrome itself comes with Puppeteer, per app (`npm install puppeteer`) |
  | `fonts-cjk` | `fonts-noto-cjk` | Chinese, Japanese and Korean text in PDFs and images |
  | `avif` | `libavif-bin` (`avifenc`) | AVIF in spatie/laravel-image-optimizer |
  | `pdftk` | `pdftk-java` | mikehaertl/php-pdftk: forms, merge, split (pulls a headless Java runtime) |
  | `libreoffice` | `libreoffice-writer-nogui`, `libreoffice-calc-nogui` (`soffice`) | DOCX, XLSX, ODT to PDF |
  | `pandoc` | `pandoc` | ueberdosis/pandoc |
  | `tesseract` | `tesseract-ocr` with English, Italian, German, French and Spanish | thiagoalessio/tesseract_ocr |

  `browsershot` and `fonts-cjk` are *libraries*: nothing to find on PATH, every item checked with dpkg instead. An apt item may name two packages, `libasound2t64/libasound2`: the first one apt has a candidate for is installed, either one installed counts — 24.04 renamed those libraries for the 64-bit `time_t` transition, a later release may drop the suffix, and the catalog keeps real package names dpkg can see, never virtual ones. After an install Cipi says what the app still has to do: Puppeteer and the sandbox for Browsershot (Ubuntu 24.04+ restricts the user namespaces Chrome's sandbox uses), a queue worker and one profile per conversion for LibreOffice, the languages for Tesseract.
- **Security scanners for [Hackly](https://github.com/andreapollastri/hackly)** (`sec-*`), so a Cipi server can run its scans:
  | Entry | Source | Installs | Hackly uses it for |
  | --- | --- | --- | --- |
  | `sec-recon` | Ubuntu | `nmap`, `dig` (`bind9-dnsutils`), `whois` | port scans, DNS, WHOIS, mail security |
  | `sec-gitleaks` | Ubuntu | `gitleaks` | secrets in repositories |
  | `sec-nuclei` | upstream 3.11.1 | `nuclei` (the release zip) | DAST, path discovery, pentests |
  | `sec-zap` | upstream 2.17.0 | OWASP ZAP (the Linux tarball) and a Java runtime from Ubuntu | baseline and pentest scans |
  | `sec-nikto` | upstream 2.6.1 | Nikto from its git tag, Perl modules from Ubuntu | pentests — Ubuntu's Nikto is 2.1.5 (2014) and writes no JSON |
  | `sec-wpscan` | upstream 3.8.28 | WPScan from RubyGems in a gem home of its own, Ruby from Ubuntu | WordPress targets |
  | `sec-trivy` | upstream 0.76.2 | Trivy's `.deb` | SCA |
  | `sec-semgrep` | upstream 1.185.0 | Semgrep from PyPI in a virtualenv of its own | SAST |
  | `sec-checkov` | upstream 3.3.26 | Checkov from PyPI in a virtualenv of its own | IaC |

  A command name works as well: `cipi package install nuclei`. Each scanner keeps its own licence: WPScan's is not an open-source one (free to test your own systems and for penetration testers, a commercial licence to sell it as a service — the install says so), and Nmap has its own (the NPSL).
- **Upstream entries: pinned, verified, kept apart.** The catalog's rule was "from an Ubuntu repository"; Ubuntu has no nuclei, ZAP, WPScan, Trivy, Semgrep or Checkov. An upstream entry is pinned in `lib/package.sh` to one version, and its download to a SHA-256 (a git tag to its commit): the server never resolves "latest", a file that does not match is refused and deleted. The 5.14.0 pins come from upstream's own manifests — the checksums file of the nuclei and Trivy releases, ZAP's `ZapVersions.xml`, the Nikto tag — and were checked against the downloaded files. Every download is a GitHub release asset, which stays where it is (Aqua's apt repository has the same Trivy `.deb` but keeps only the latest few versions: a pin there would break at their next release). Python and Ruby tools are pinned by version, their dependencies resolved by pip and gem; Semgrep and Checkov start through a wrapper that puts their virtualenv first on PATH, so the helpers they start by name (`pysemgrep`, `semgrep-core`) are their own and not what a pipx install left in `/usr/local/bin`. ZAP takes Java 21, 17, or the release's default JRE when those are gone. Each entry lives in `/opt/cipi/packages/<id>/<version>`, `current` points at the live version, its commands are linked into `/usr/local/bin`; a command already there that is not Cipi's (Hackly's own installers put `nuclei` in `/usr/local/bin`) is left alone unless `--force` at the server's shell — never from the panel. The apt packages an entry needs come and go with it, recorded per entry — one that is already there only as a dependency of something else (the Java runtime `pdftk` brought) is kept for the entry too, so removing the other package does not take it away under it, and goes back to a dependency when the entry is removed; build tools (WPScan's `build-essential`, `ruby-dev`) are removed right after the build. An install that fails leaves the server as it was: what apt installed for it goes back, the leftovers of a killed install are cleared by the next one, and a repair that fails keeps the entry's record so that `remove` still works. A newer pin arrives with a Cipi release: `cipi package list` shows the entry as outdated, `cipi self-update` names it, installing it again updates it (new version first, `current` swapped, old one removed). They are not updated by unattended-upgrades. The panel installs and removes these too, like the rest of the catalog.
- **`scripts/package-pins.sh`** (for maintainers, not servers): compares every pin with upstream, `--write` fills or fixes them, `--download` also hashes the files themselves. `tests/verify-5.14.0.sh` fails while an upstream download has no hash.
- **One `cipi package install` or `remove` at a time** (`/run/lock/cipi-package.lock`): the panel's queue and a shell can meet; a second one waits. apt's own processes do not inherit the lock.
- **`chromium` and `wkhtmltopdf` stay out**, and the refusal says why and what instead: Chromium on Ubuntu is a snapd transitional package (→ `browsershot` and Puppeteer's Chrome); wkhtmltopdf is archived upstream, its Qt WebKit unpatched (→ `browsershot`).
- **`cipi package list --json`** adds `kind` (`tools` | `libraries`), `binaries`, `missing`, `source` (`ubuntu` | `upstream`), `version` (the pinned one), `installed_version` and `outdated` per entry, and `packages` names what is installed (`libasound2t64` on 24.04). `partial` no longer counts what other packages pulled in: an entry is partial only when one of its items was installed on purpose (so `sec-recon` on an image that ships `dig` reads as not installed, not as half-installed). The list asks dpkg once for the whole catalog instead of once per package and per question — 0.3 s instead of almost 3 on a small machine, more on a server's dpkg database, with the panel waiting on it. A package installed for two architectures counts as installed.
- **The panel installs and removes optional packages** (cipi/gui 4.6.0, cipi/api 1.44.0: `POST|DELETE /api/packages/{id}`): its sudoers allow `package install *` and `package remove *`. The catalog is what makes this safe — a name outside it is refused before apt sees it. From the panel (sudo as `www-data`) `--force` is ignored, so the 1 GB free-space check holds, and so is `--autoremove`.

- **`cipi nginx show|edit|set|reset <app>` — an app's own nginx directives.** The vhost of an app is Cipi's: it is written again at every alias, certificate, PHP, basic auth or routing change, so an edit of `/etc/nginx/sites-available/<app>` never lasted. What lasts now is a text of the app's own — headers, caching, limits, rewrites, `location` blocks — kept in `apps.json` (so it follows `cipi sync`) and included in the server block of every kind of vhost (Laravel, Octane, custom, Node, under an app-wide redirect), before `location /`:
  - `cipi nginx edit <app>` opens it in `$EDITOR`; `cipi nginx set <app> --file=<path>` (`-` for stdin) takes it from a file; `cipi nginx show <app> [--json]`; `cipi nginx reset <app>`.
  - Every change is tested with `nginx -t` before nginx reloads. Refused, the app's settings and its vhost go back to what they were, and nginx's reason is shown by line (`line 3: unknown directive "foo"`); `edit` offers the editor again on your text. A configuration already invalid is not touched. A location Cipi defines cannot be defined twice: nginx says so.
  - The directives live in a file of their own (`/etc/nginx/cipi-custom/<app>.conf`). nginx parses an included file on its own: a `}` in it cannot close the server block, and a block it opens must be closed in it.
  - **From the API a subset of the language** (`lib/nginx-lint.sh`, a list of what is allowed; `--strict` applies it at the terminal). The whole language would make a token root: nginx opens an `access_log` or `error_log` path and reads an `include` as root, `server_name` takes another app's domain, `listen` opens a port, a `*_pass` reaches another app's PHP socket or a database on the loopback. So through `cipi api`: no log path (`access_log off;` only), `include`, `listen`, `server_name`, `*_pass`, certificates, `auth_basic_user_file`; `root` and `alias` only under `/home/<app>/`; anything not on the list is refused by name. The check reads the text the way nginx does (quotes, comments, `${var}`), so a brace in a comment or a quoted directive name gets nothing past it. The API takes the text as `--content-b64`, never a file of the server; reverse proxies and redirects stay with `cipi proxy` and `cipi redirect`, which check where they point.
  - `cipi app delete` removes the file. 32 KB per app, no control characters. Sudoers of the API: `nginx show|set|reset` — not `edit`, `upgrade`, `default-server`.
- **`cipi nginx real-ip cloudflare` — the visitor's address behind Cloudflare's proxy.** A domain proxied by Cloudflare (the orange cloud) reaches nginx from Cloudflare's addresses: the access log, fail2ban, CrowdSec and the app all saw Cloudflare, and the only way to change it short of a Zero Trust tunnel was to write the nginx configuration by hand. One command now does what `cipi zt enable` did for its tunnel, without the tunnel:
  - nginx's `real_ip` module is given Cloudflare's IPv4 and IPv6 ranges and `CF-Connecting-IP`: a request from one of the ranges gets the visitor's address, a request from anywhere else keeps the address of its connection — the header cannot be forged by reaching the server directly. One setting for the whole server, right for the domains behind Cloudflare and without effect on the others. A PHP-FPM app sees it as `REMOTE_ADDR` (`$request->ip()` in Laravel, no TrustProxies change for the address); Octane and Node apps get it in `X-Forwarded-For`, as they do for a direct visitor.
  - fail2ban never bans Cloudflare's ranges and CrowdSec whitelists them (a ban on Cloudflare takes every proxied site down); `cipi crowdsec enable` behind a proxy no longer needs `--force`, and its refusal names the command.
  - the ranges are Cloudflare's public list (no token), fetched again every night; offline, the previous ones stay.
  - `nginx -t` runs before the reload: refused — another `real_ip_header` in `nginx.conf`, say — the file is taken back and nginx's reason shown; a `real_ip` configuration Cipi did not write is left alone.
  - `cipi nginx real-ip status [--json]`, `refresh`, `off [--yes]`. `off` says what it risks when CrowdSec or fail2ban run (with a domain still proxied they would see, and could ban, Cloudflare) and asks. With Zero Trust enabled the file is shared: `off` leaves it until `cipi zt disable`, and `cipi zt disable` leaves it when this command turned it on.
  - A terminal command: not in the panel's sudoers. A firewall ban still stops direct connections only — a visitor who comes through Cloudflare is blocked at Cloudflare.
- **`cipi deploy <app> --audit --json`: the title of each commit.** Every record gets `subject`, the first line of its commit's message, read when asked from the app's own clone (Deployer's mirror, `htdocs` for a custom app) as the app user, one `git` for all of them. It is not written to the ledger and no hash covers it — the record says which commit went live, the clone says what it is called; a commit the clone no longer has gets none. Control characters are taken out and it is cut at 200 characters: whoever can push chooses it. The table of `--audit` is unchanged.

### Changed

- **`cipi help` lists the commands in alphabetical order**, as `php artisan list` does: the commands that stand alone (`domains`, `pending`, `self-update`, `status`, `use`, `version`), then the namespaces from `alias` to `zt`, and inside each its commands. They followed the order of the help topics — `status`, `version`, `self-update`… then `disk`, `autoupdate`, `reboot`, `service`, `app` — which made a command hard to find in a list of 329. The topics named by *Unknown help topic* are alphabetical too, and made from the one list of topics (they were typed twice). `cipi help <topic>` and `cipi help all` keep their own order: there the commands are grouped by what they do, with their notes under them.

- **`cipi firewall deny` goes ahead of every allow** (`ufw prepend`, `ufw insert 1` where it is missing). UFW stops at the first rule that matches: a deny added after an allow of the same port let the traffic in all the same. It also takes `--from=` and `--proto=`.
- **What keeps the server reachable is not closed from here**:
  - `deny` of the SSH port, 80 or 443 to everyone, and `remove` of the rule that opens them to everyone, are refused — a range that takes one of them in too. One address can still be denied (`--from=`).
  - `block` refuses a range that takes in the address of the SSH session giving the command, and so does `deny --from=` on the SSH port; ranges wider than /8 (IPv4) or /16 (IPv6) are refused.
  - `allow` to everyone refuses to reopen what a Zero Trust lock keeps closed (`cipi zt lock http|ssh`): it says which `cipi zt unlock` does it.
  - `--force` gets past these at the server's shell. Coming from the panel (sudo as `www-data`) it is ignored, whatever the panel sends; so is `crowdsec enable --force`, which skips the RAM and real_ip checks — the panel gets them as they are. Enabled from the panel, CrowdSec does not look for an SSH session to allowlist (there is none).
- **`cipi package remove` takes the entry and nothing another package needs**, computed before anything changes and shown with the question:
  - a tool: its packages and the dependencies only they needed (`pdftk` takes its Java runtime). Only what was installed on purpose: a tool another package pulled in (`dig`, for `ubuntu-standard`) stays. A removal that would take another package with it — one that depends on the entry — is refused, nothing changed; `--force` at the server goes ahead;
  - libraries: marked as automatically installed, then only those nothing uses any more go (`browsershot` leaves `libcairo2` to the php-imagick that needs it); put back as they were on abort. Libraries other packages pulled in were never the entry's: an entry with only those is "not installed";
  - orphans that were already there are left alone. They used to be listed and offered on every removal; `--autoremove` at the server still takes them.
- **`cipi package install` and `remove` without a terminal need `--yes`** ("never implicit"), instead of reading an empty answer as no.
- `firewall allow`, `deny`, `remove`, `block`, `unblock` are written to `cipi.log`, and say when the rule was already there, when it did not exist, and when UFW is inactive.

### Fixed

- **On a server that runs MySQL, `cipi db create` still said `✓ Engine: mariadb`.** Since `cipi db switch mysql` (5.13.0) port 3306 can run MySQL under the engine id `mariadb`, and the messages that print the id named a server that was not installed. `db create`, `list`, `link`, `unlink`, `delete`, `backup`, `restore`, `password`, `default` and the notifications of a created or deleted database now say `mysql` there — a name `--engine=` takes too. On a MariaDB server, for PostgreSQL, and through the API (whose parser, like those of the releases already installed, reads `mariadb` / `pgsql` in these lines) nothing changes.

- **`cipi ban unban 1.2.3.4` unbanned 11.2.3.45** — and `198.51.100.2` matched `198.51.100.20`: the address was looked for as a substring of fail2ban's list, every dot a wildcard. It is matched whole now. `ban unban` takes nothing but an address (a CIDR for CrowdSec ranges, `cscli decisions … --range`); an option or shell characters are refused before fail2ban-client and cscli see them.
- `cipi ban list` and `unban` no longer stop under `set -o pipefail` when fail2ban answers without a jail list.
- `cipi crowdsec allow|unallow` accept as IPv6 only hex digits, colons and a mask (`*:*` was enough: the value is written into a YAML allowlist), and `unallow` validates its argument before grep reads it as one.

### Upgrade

- `cipi self-update` rewrites the panel's whitelist, as on every update; no migration. The API's new abilities for an app's nginx directives are `nginx-view` and `nginx-manage`: tokens created before do not have them. **Not verified against a real nginx:** the include of the app's file in each kind of vhost, the `real_ip` file and nginx's own messages (the suite uses a stub); `cipi nginx edit` at a terminal; `cipi db create` on a real MySQL server. Then `cipi api update` (cipi/api 1.44.0) on every managed server and `cipi gui update` (cipi/gui 4.6.0) on the panel's — the Firewall tab needs all three, and a token with `firewall-view` / `firewall-manage` (`cipi api token create`; a `--full-access` token has them).
- `tests/verify-5.14.0.sh` (283 checks) reads the order of `cipi help` from the real entry point, and runs `cipi nginx real-ip` against stubs of curl, nginx, systemctl and fail2ban (on, a refresh offline and with a new range, a refusal, a foreign configuration, off, with Zero Trust), the engine a database message names, `cipi nginx` against stubs of nginx and systemctl and the real vhost templates (set, a regeneration, a custom app, an app-wide redirect, a refusal put back, twenty texts the API must not take), reads commit subjects from a real Git mirror, and runs the firewall commands against a ufw stub that keeps its rules as ufw 0.36 does, and fail2ban, cscli, systemctl and sshd stubs: the JSON, both families, comments, removals, `prepend` and its `insert 1` fallback, the protected ports (sshd's own), the session and Zero Trust guards, `--force` from the shell and from the panel, the threshold, `ban unban` on near-identical addresses, CrowdSec's state and decisions, the sudoers (visudo, 40 commands per rule) and the compliance control on a panel database. For `cipi package`, apt, dpkg and apt-mark are one model of installed packages, their marks and dependencies: the catalog, both names of the renamed libraries (24.04 and a release without the suffix), a library with no candidate, installs and removals with what they leave (a library another package needs, older orphans, a reverse dependency), `--force` and `--autoremove` from the shell and from the panel, and an abort putting the marks back; for the upstream entries, a mirror for curl and stubs of git, gem and pip: install, the pin checked, a mismatch or a missing pin refused with nothing left behind, a commit that moved, a command Cipi did not install (from the shell with `--force`, never from the panel), outdated and updated, removal with the apt packages only it needed, a dependency shared with another entry, a repair and a first install that fail, build tools gone after the build, a `.deb` apt has from elsewhere; `tests/verify-5.2.2.sh` follows the panel's new rights. **Not verified on a real server:** ufw 0.36's `prepend` on Ubuntu 24.04 and 26.04 with IPv4 and IPv6 rules, `ufw --force delete` by rule, `crowdsec enable` started from the panel's queue; the new packages' apt names were checked against packages.ubuntu.com, not installed on 24.04 and 26.04 — nor Chrome started by Browsershot against the `browsershot` libraries; the upstream entries were not installed on a Cipi server either. Run for real, outside a server: `sec-nuclei` (downloaded, verified, unpacked, `nuclei -version` → 3.11.1), `sec-zap` (the same, `zap.sh -version` → 2.17.0 on Java 21) and `sec-nikto` (the tag cloned at its pinned commit, the wrapper started), each through its link and then removed; both Trivy `.deb`s were downloaded and hashed. The virtualenv and gem-home mechanics were run with the real `python3 -m venv`, pip and gem on a local wheel and a local gem (the command through its link, its own helpers first on PATH). Not run: the apt steps, and the real Semgrep, Checkov and WPScan from PyPI and RubyGems (their dependency trees and native builds, also on Ubuntu 26.04's Python and Ruby).

## [5.13.1] — 2026-11-24

### Fixed

- **`cipi db switch mysql` stopped right after "Checking the MySQL packages...", with nothing said** (Ubuntu 24.04 and 26.04). The candidate came from `apt-cache policy mysql-server | awk '/Candidate:/{print $2; exit}'`. Ubuntu Server's `awk` is gawk (byobu depends on it), which reads lines as they arrive: it exits at the candidate line, apt-cache — which flushes a line at a time — dies of SIGPIPE writing the version table, and under `set -o pipefail` the assignment fails, so `set -e` ended `cipi`. Nothing had been changed yet. apt's output is now read whole (`_db_apt_candidate`), and when there is no candidate the first lines of `apt-cache policy` are shown. The same pattern is gone from `cipi service upgrade` / `cipi autoupdate` (`_stack_upgrade_candidate`) and from CrowdSec's SSH client lookup.
- The rest of the switch, looked at for the same kind of stop: the MySQL version read after the install, and a rollback that stopped at its first failing step (packages, data directory) — every step is now tried and a failure is reported.
- Pipelines in the 5.13.0 deploy code that a consumer leaving early could fail: the deploy wrapper's "is it still running" and "was the lock refused" checks, the branch read from `deploy.php`, `cipi deploy`'s "a deploy is running" check and the paused commit.

### Added

- **A stop that nothing checked says where it happened**, instead of leaving you at the prompt: `[ERROR] Stopped unexpectedly at db.sh:986 in _db_switch_run() (exit 141): …`. Not after an error that was already printed, and not for failures inside `$(…)`, pipelines or subshells, which the command that runs them judges.
- **`cipi help` lists every command like `php artisan list`**: Usage, Options, then Available commands — the top-level ones, then one namespace per command family, commands in green, descriptions in one column — built from the topics' own lines, so it cannot drift from `cipi help <topic>`. In a terminal it opens in `less` (quits when it fits). `cipi help <topic>` and `cipi help all` show the command in green and its arguments dimmed; `help all` now includes `use` and `credentials`.

### Upgrade

- `cipi self-update`. `tests/verify-5.13.1.sh`; `tests/verify-5.13.0.sh` now runs the switch under `set -euo pipefail`, with an apt-cache that writes a line at a time and an awk that reads like gawk — 5.13.0 fails it the way it failed on the servers.

## [5.13.0] — 2026-11-24

A deploy that fails should not need anyone to unlock anything: fix the code, push, and the webhook deploys it. Most of that was already true — since 5.9.0 a deploy that fails releases its own lock (`deploy:failed` → `deploy:unlock`) — but two things still got in the way, and the one thing worth holding back was not held back. Deploys no longer wait for the jobs in progress either (#536). Backups can leave folders out, and port 3306 can run MySQL instead of MariaDB.

### Fixed

- **The panel's Access tab showed raw output — `[1mBasic auth — <app>[0m ━━━ Status [2mdisabled[0m` — on every app.** Since 5.11.0 `cipi basicauth status` (and `enable`, and `agent status`) read the vhost's cipi/agent marker with `grep | head | sed`; under `set -o pipefail` the grep that finds no marker — every app without one — failed the assignment, and `cipi` exited 1 right after printing its first lines. The API took the exit code for an error and passed the output, colours included, as its message. The helper never fails now. `basicauth enable` reported a failure after enabling for the same reason.
- **Deploys failed on `workers:stop` after 300 seconds and left Horizon in STOPPING** ([#536](https://github.com/cipi-sh/cipi/issues/536)). Before switching `current`, the deploy ran `cipi-worker stop`: `supervisorctl stop` on every program of the app, which waits for each to exit — up to `stopwaitsecs`, an hour for Horizon and the queue workers so that a running job can finish — while Deployer gives a command 300 seconds. With a long job in progress the deploy failed (exit 255), `current` stayed on the previous release, Horizon stayed in STOPPING and nothing started it again; the deploys that went through waited for the jobs in hand (2–3 minutes instead of ~40 seconds). Deployer swaps `current` atomically (`mv -T`), so nothing has to stop before the swap:
  - `cipi-worker stop` changes nothing any more (the `deploy.php` files that call it need no change);
  - `cipi-worker restart`, after the swap, does not wait for the jobs: Horizon and the queue workers get SIGTERM — they finish the job in hand and exit, and Supervisor (`autorestart`) starts them again on the new release; Octane, Reverb and other programs are restarted, waiting 90 seconds at most each (`CIPI_WORKER_RESTART_WAIT`); a program not running is started; one still STOPPING is started in the background as soon as it has stopped.
  - Octane keeps serving until its restart after the swap, instead of being down from before it.
  - The panel's "Unable to connect to server" after ~600 s, the deploy history layout and the panel language are cipi/api and cipi/gui matters.

- **A push that arrived while a deploy was running was lost, and reported as a failed deploy.** The per-minute cron moves `~/.deploy-trigger` and starts `cipi-app-deploy` also while a deploy is in progress; Deployer refused the second run ("Deploy locked by …"), the wrapper reported it as `FAILED`, sent the failure alert, and the commit it was for never deployed until the next push. `cipi deploy --status` said "it deploys when this run ends", which was not true. Now a trigger that finds a deploy in flight goes back in the queue and deploys when that one is over:
  - another automatic deploy, before, during or after Deployer (post-deploy steps, healthcheck, auto-rollback): `~/.deploy-running` holds the PID of the wrapper at work; a directory left by a run that was killed does not block;
  - `cipi deploy` or the panel while Deployer runs (Deployer always runs as the app user);
  - the very same second, Deployer's own lock decides and the push is queued again instead of reported as failed.
  - Several pushes in the meantime make one deploy, of the branch as it is then. A newer trigger is never overwritten.
- **A lock left by an interrupted deploy** (a reboot, a kill — a deploy that fails releases its own) is removed by the next deploy, automatic or by hand, when no Deployer of the app is alive, and the deploy log says so. `cipi deploy <app> --unlock` is no longer needed for it.
- **`cipi deploy <app>` while a deploy of the app is running** stops at once with "A deploy of '<app>' is running", instead of taking a database snapshot and being refused by Deployer as a failed deploy.

### Added

- **`cipi app env <app> --order=K1,K2,…`** — puts the keys of `.env` in that order (the panel's drag and drop). The list names every key once; anything else is refused and the file is left as it was. A key moves with its line(s) untouched (value, quotes, `export`) and the comments right above it; comments after a key stay with it; a blank line that started a group stays in front of the key that started it; a header stays first and the tail last. Applied after `--set`/`--unset` in the same call, so a new key can be placed where it belongs.
- **`cipi basicauth status <app> --json`** — `{app, enabled, users, agent: {mode, public_prefix}}`, and **`cipi db engines --json`** — `{default, engines: [{engine, status, port, default, server, label}]}`, where `server` is `mariadb` or `mysql` for the engine `mariadb`. What the panel reads, with no colours to parse out. The text forms are unchanged for older APIs; the panel's whitelist allows `cipi db engines --json`.
- **Backups can leave folders out: `--exclude-paths`.** An uploads folder of a terabyte is better kept with rsync than in a nightly tarball. `cipi backup profile add|edit <name> --exclude-paths=storage/app/uploads,*.mp4` — tar exclusion patterns matched against the names inside the app archive (relative to the app: `shared/…`, `htdocs/…`), after any `/` and with wildcards that cross `/`: `storage/app/uploads` leaves out `shared/storage/app/uploads`, `*.mp4` every video. `<apps>:<pattern>` applies to the apps of that name or glob only (`shop:storage/app/uploads`). Emptied again with `--exclude-paths=`.
  - Absolute paths (which never match a name in the archive), and patterns that would leave the whole app out (`*`, `shared`, `htdocs`), are refused.
  - `--dry-run` and the run itself say what each app leaves out; the archive's `meta.json` records it (`excluded_paths`), so a restore knows which folders come back from elsewhere.
  - `cipi.yml`: `exclude_paths` in a backup profile, validated the same way, exported by `cipi yml export`.
- **MySQL instead of MariaDB on port 3306: `cipi db switch mysql`.** MariaDB stays the default; MySQL is only ever an explicit choice, from the command line.
  - **Only on a server with no databases on port 3306** (no database, no app on it, nothing in the registry): the data is not converted. No in-place upgrade exists between the two, and what a dump cannot carry — MariaDB's `uuid`/`inet6` types, sequences, queries an app sends that only one of them understands — would surface later, in the apps. A server in use moves the way an app moves anywhere: a new server, `cipi db switch mysql` there before its first app, then `cipi sync` — this server stays as it was, the way back.
  - MySQL from the Ubuntu archive (8.4 LTS on 26.04; 8.0 on 24.04, where Ubuntu backports its security fixes): no repository or key of its own. The MariaDB.org repository is removed.
  - Checked before anything stops: a `mysql-server` candidate, and an apt simulation of the removal — when removing MariaDB would also remove anything but its own packages and client libraries (a Perl or Python driver, a monitoring agent), nothing changes. Then: MariaDB stopped, its data directory kept aside (`/var/lib/mysql.mariadb-<time>`), its packages purged (`libmariadb3` stays), MySQL installed with the same root password (`caching_sha2_password`) and Cipi's tuning (`/etc/mysql/mysql.conf.d/99-cipi.cnf`: buffer pool by RAM, `innodb_redo_log_capacity`, X protocol on localhost), kept off unattended-upgrades like MariaDB. When the install fails, the previous server is put back with its data directory.
  - `cipi db switch mariadb` goes back, on the same terms. `--yes` is required where no terminal can confirm it. Not in the panel's whitelist; `cipi db install mysql` (which the panel may run) never switches, it points to `cipi db switch`.
  - The engine keeps its id `mariadb` — in `apps.json`, `databases.json`, the backup layout, `cipi.yml` and the API — so nothing that stores or exchanges it changes shape; apps keep `DB_CONNECTION=mysql`. Everything that runs the server follows it: the client (`mysql`), the unit (`cipi service`, `cipi monitor`), `cipi db upgrade`, the nightly autoupdate and `cipi pending` (MySQL's packages), `cipi disk`, `cipi reset db-password`, the credentials and the URL printed at app creation (`mysql+ssh://` for TablePlus) and the labels.
  - **Dumps cross between the two:** a restore (`cipi db restore`, `cipi sync`, a backup) into MySQL drops MariaDB's sandbox line (`/*M!999999\- enable the sandbox mode */`, which the mysql client refuses) and maps its UCA 14 collations to MySQL's 0900 ones; into MariaDB, the 0900 collations become UCA 14. Rows of data are never touched.
  - Notification trigger `db_switch`.
- **A commit that failed does not deploy again by itself.** When an automatic deploy fails with the code in hand (its release has a `REVISION`), that commit is written to `~/.dep/cipi-paused-commit`, and automatic deploys of the same commit stop before Deployer: a redelivered webhook or a cipi/agent retry does not build it again (`===== deploy skipped … commit=<sha> …` in the deploy log). The head of the branch is asked of the remote with the deploy key, as Deployer does; a remote that does not answer holds nothing back.
  - **A new commit deploys as usual** and clears the pause. So do a deploy by hand that succeeds (`cipi deploy`, the panel) and `cipi deploy <app> --unlock`.
  - A deploy that fails before the code was fetched (SSH, disk, Deployer itself) pauses nothing: it is not the commit's fault.
  - The failure alert says which commit is paused and how to retry it.
  - `cipi deploy <app> --status` shows it (`Paused`), and `--status --json` has `paused_commit` (null when none).

### Changed

- `cipi deploy <app> --unlock` also resumes a paused commit; `--status` describes a leftover lock as one the next deploy removes.

### Upgrade

- Panel: cipi/api 1.43.0 and cipi/gui 4.5.0 read these (basic auth and engines as JSON, the `.env` order — rows dragged in the Environment tab —, `exclude_paths`, the paused commit, MySQL). cipi/sdk: `env()->update(…, order:)` and `env()->reorder()`; cipi-cli: `apps env order`, `apps env set --order`, `backup profile --exclude-paths`, the paused commit in `deploy status`, MySQL in `db engines`. `cipi self-update` rewrites the panel's whitelist, as on every update.
- No migration: `cipi self-update` installs the new `/usr/local/bin/cipi-app-deploy` and `/usr/local/bin/cipi-worker` as on every update. The crontab line and the `deploy.php` files are unchanged; backup profiles without `exclude_paths` leave nothing out.
- `tests/verify-5.13.0.sh` (78 checks) runs the wrapper against a Deployer stub (lock, `latest_release`, `REVISION` as Deployer 8 keeps them) and a local Git remote: a push during a running deploy (by hand and automatic), a guard left by a killed run, a stale lock, a failing commit and its redelivery, a fix, an early failure, an unreachable remote, a newer trigger. `cipi-worker` against a stub Supervisor (signals, restarts, a slow one, a program left STOPPING). Backup exclusions against real tar and the `cipi.yml` validator. `basicauth status` under `set -euo pipefail` and its JSON, `.env` reordering on a file with a header, groups, comments, quotes, `export` and a key set twice. `cipi db switch` both ways and its rollback against stubs of apt, dpkg, systemd and the two clients, the dump filter on MariaDB and MySQL dumps. **Not verified on a real server:** the MySQL packages of 24.04 and 26.04 installed over a purged MariaDB, PHP's connection to MySQL with `caching_sha2_password` over 127.0.0.1, Horizon's and the queue workers' handling of SIGTERM under Supervisor.

## [5.12.1] — 2026-11-24

### Fixed

- **Release numbers started again from 1 after 5.10.0, and deploys stopped at `Release name "2" already exists`.** Deployer 7 and 8 number a release from `.dep/latest_release` and keep the list in `.dep/releases_log`; Deployer 6 numbered from its own `.dep/releases` and wrote neither. On the servers that 5.10.0 moved from Deployer 6 (what `deployer.org/deployer.phar` served) to Deployer 8, the first deploy of every app made release `1` next to the old ones (`59 60 61`). Those were no longer in Deployer's list, so cleanup never removed them and `dep rollback` could not go back to them, and as soon as a name was already taken by an old directory the deploy failed at `deploy:release`. Servers that were already on Deployer 7 were not affected.
  - **`deploy.php` gets a `release_name` that never repeats a release already in `releases/`**: the highest of `.dep/latest_release` and the highest numbered directory, plus one (`lib/deployer/release-name.php`, appended by `deployer_release_name_ensure_hook`, as the audit hook is). Laravel, Octane and Node apps; the custom recipe has no releases. Written into every new `deploy.php` and on `cipi sync` import. It also covers a `releases/` edited by hand, such as removing a release and pointing `current` back at an older one.
  - **`deployer_release_state_repair`** (as the app user, idempotent) raises `.dep/latest_release` to the highest release, and puts the Deployer 6 releases back in `.dep/releases_log`, before the ones Deployer 8 made, with the dates of Deployer 6's own list (or of the directory). Each line it adds is marked `"imported"`. Skipped while a deploy holds the lock.
  - `cipi compliance` does not report the imported lines as releases missing from the audit ledger.

### Upgrade

- `lib/migrations/5.12.1.sh` runs both for every app and prints what it changed (`release counter 1 → 61 (next release: 62)`, `Deployer 6 releases 59 60 61 imported`). No release is renamed, deleted or switched: `current` stays where it is. The next deploy follows the highest release (`62`), and its cleanup removes old releases past `keep_releases`, Deployer 6 ones included.
- `tests/verify-5.12.1.sh`.

## [5.12.0] — 2026-11-23

The panel's server page had an SMTP tab and nothing else: Resend, SES, Slack, Discord, Mattermost, Google Chat, Telegram, ntfy, Pushover and webhooks, and the 100-odd triggers, were CLI only. This release gives the panel API what it needs to manage all of them (API 1.42, panel 4.4).

### Added

- **`cipi notification update <id> [flags]`** — change a channel in place. Every flag left out keeps its stored value, secrets included, so a form that never shows a token back can still change the recipients or the chat id. `--clear-secret` makes a webhook unsigned. The type of a channel does not change (remove it and add another). `update smtp` is `smtp configure` on top of the stored values, never interactive.
- **`cipi notification triggers --json`** (also `triggers list --json`) — every trigger with its id, category, label and state, in catalog order, and how many are on.
- **`cipi notification triggers set --on=a,b --off=c,d`** — many triggers at once, in one write; every name is checked first, an unknown one changes nothing.
- `cipi notification status --json` lists the channel types (`types`, SMTP first).
- The panel's sudoers whitelist allows `cipi notification status --json`, `triggers --json|set|enable-all|disable-all|reset`, `add`, `update`, `remove`, `test`, `enable`, `disable`. Secrets travel as flags, as `smtp configure` always did; the API runs these synchronously, so they never land in the panel's jobs table.

### Changed

- **`cipi notification test <id>` fails when the channel refuses the request** (HTTP error, timeout) with exit 1, instead of reporting "Test sent". A test now reaches a disabled channel too, so you can try it before turning it on. Delivery of real notifications is unchanged: best-effort, never blocking.
- Adding a channel whose id exists points to `cipi notification update <id>`.

### Upgrade

- `lib/migrations/5.12.0.sh` rewrites the panel whitelist (only where a panel is installed; checked with `visudo` before it replaces the old one). Channels and triggers are untouched.
- `tests/verify-5.12.0.sh`.

## [5.11.2] — 2026-11-23

### Fixed

- **The panel still got "sudo: I'm sorry www-data. I'm afraid I can't do that" for metrics after 5.11.1, on servers with sudo-rs** (the default sudo of Ubuntu 26.04, 0.2.13). The panel's whitelist was one rule listing every command, and with the 5.11.0 additions it reached about 138 items: sudo-rs refuses a list that long (`syntax error: too many items in list`, at item 128). The migrations saw the file fail `visudo`, put the previous one back with a warning easy to miss, and the panel was left without `cipi metrics …` and `cipi basicauth agent`. Classic sudo has no such limit, which is why it did not show elsewhere.
- **The whitelist is now written as rules of at most 40 commands** — sudo reads them exactly as one — so it can grow again without meeting the limit.
- `write_cipi_api_sudoers` writes to a temporary file, checks it with `visudo -c -f` and only then puts it in place: a whitelist that does not validate never reaches the sudoers directory, the previous one stays, and visudo's own message is printed instead of a generic warning. Migrations and `self-update` (which refreshes the whitelist on every update since 5.11.1) go through it.
- `lib/migrations/5.11.2.sh` runs the 5.11.0 steps again (idempotent) with the new writer.
- `tests/verify-5.11.2.sh`: a visudo with sudo-rs's limit, one that refuses the file, every command still present after the split, the real visudo when installed.

## [5.11.1] — 2026-11-23

### Fixed

- **"sudo: I'm sorry www-data. I'm afraid I can't do that" in the panel's Metrics tab.** The panel's sudoers whitelist is rewritten by migrations only; a 5.11.0 migration that did not finish — the first 5.11.0 build could wait up to 15 minutes on a busy apt, and an update stopped there never reached the sudoers step — left the panel without `cipi metrics …`. `lib/migrations/5.11.1.sh` runs the 5.11.0 steps again (all idempotent: sqlite3, collector and cron, sudoers, basic auth vhosts).
- **self-update now refreshes the panel sudoers on every update**, after the migrations, validated with `visudo` (the previous file is kept when the new one does not validate): the whitelist always matches the installed cipi.

## [5.11.0] — 2026-11-23

`cipi health` and `cipi monitor` say *that* something is wrong, and alert when it happens. Neither kept a past: the 5xx spike at 03:10, the app whose memory crept up for a week, last month's uptime. This release keeps one — on the server, in SQLite, with nothing listening on a port — and puts it in the panel with charts.

It also answers a long-standing annoyance: an app behind basic auth could not receive Git webhooks or MCP calls through cipi/agent, because neither can send the site's password. The agent's routes now stay reachable, and only those.

### Added

- **`cipi metrics` — metrics and health history** (`lib/metrics.sh`). A collector, `/usr/local/bin/cipi-metrics`, runs every minute from `/etc/cron.d/cipi-metrics` as root (one run at a time, `flock`; niced). One pass reads:
  - **host:** CPU busy % (from `/proc/stat`, since the previous run), load 1m, memory % and MB in use (`MemAvailable`), swap %, root filesystem %, network bytes/s in and out (every interface but `lo`).
  - **per app:** CPU % of one core and resident memory of the app user's processes — CPU from the ticks each PID gained since the previous run, so a process that started in between counts in full and one that ended stops counting (`ps %cpu` is a lifetime average); PHP-FPM children and `pm.max_children`, and how many times the pool **hit `pm.max_children`** in that minute (counted in `/var/log/php*-fpm.log`) — the warning that usually goes unread; **requests and 5xx per minute** from the app's nginx access log (read from where the previous run stopped, by inode and offset, so logrotate is followed); queue worker programs running and configured (Supervisor).
  - **healthcheck:** the URL of every app that has one (`cipi health set`) is probed every minute — status, expected or not, and response time — 8 apps at a time, 10 seconds each at most. `cipi metrics probe off` stops it (the 5-minute check of `cipi health` is not affected).
- **Storage: SQLite in `/var/lib/cipi-metrics/metrics.db`** (root, `0600`; the directory is `root:www-data 0750` for the OpenMetrics file). "Wide" tables — one row per scope (host, `app:<name>`) and minute, one column per metric — because one row per metric per minute meant about 180 MB a week for ten apps:
  - `samples` every minute, kept **7 days** (`raw_days`);
  - `rollups` average and maximum per **15 minutes** (`resolution_minutes`), kept **30 days** (`rollup_days`), with the number of minutes behind each, so uptime over a month is weighted correctly;
  - `events` kept **90 days** (`events_days`): every change of state of a `cipi monitor` check, healthcheck incidents (opened at the third failure in a row, the debounce of `cipi health`; closed at the first success, with how long it lasted), every release put live (`deploy`, with the post-deploy verdict) and heartbeat failures.
  - About 2 MB per app per week of raw data and a third of that per month of rollups: 20–30 MB for ten apps on the defaults. The hourly prune gives freed pages back (`auto_vacuum = INCREMENTAL`).
  - A metric a later version adds becomes a column of an existing database (`ALTER TABLE … ADD COLUMN`) the first time it is opened.
- **Retention is configurable:** `cipi metrics retention [--raw=7d] [--rollup=30d] [--resolution=15m] [--events=90d]` (raw 1–90 days, rollups up to 400 and never shorter than raw, resolution 5/10/15/30/60 minutes, events 7–730 days). Kept in the vault as `metrics.json`; a value out of range in a hand-edited file falls back to the default instead of deleting everything. `cipi metrics prune` applies it now, `cipi metrics reset --yes` deletes the history.
- **Reading it:**
  - `cipi metrics` — the server now, and per app CPU, memory, requests, 5xx, healthcheck and uptime over 24 hours, with the last hour as a sparkline; the last events. `--json` is the one call a dashboard needs (latest values, a 5-minute trend over the last hour per app, uptime 24h/7d/30d, events, collector state).
  - `cipi metrics show [--app=<app>] [--metrics=cpu,mem] [--range=24h|7d|30d] [--from= --to=] [--json]` — about 240 points whatever the range: within the raw retention from the minutes, beyond it from the rollups plus the minutes not rolled up yet. Without `--json`: min, average, max and a sparkline per metric.
  - `cipi metrics uptime [<app>] [--range=30d] [--json]` — uptime %, minutes down, average response time, incidents, and uptime per day.
  - `cipi metrics events [--app=] [--source=monitor|health|deploy|heartbeat] [--range=7d] [--json]`.
  - `cipi metrics status [--json]` — collector, last run and how long it took, database size and rows, retention, heartbeat, OpenMetrics. `--json` never carries a secret: the heartbeat URL is reported down to its host, the OpenMetrics token as `token_set`.
- **Heartbeat** — `cipi metrics heartbeat set <url> [--every=1]`, `off`, `test`, `status`. Every N minutes the collector calls the URL (healthchecks.io, Uptime Kuma's push monitor, Better Stack, Boogle, …). When the server is down, or the cron is, the calls stop and the receiver alerts: the one failure a server cannot report about itself. A failed call is recorded as an event, once, and once when calls work again.
- **OpenMetrics endpoint, off by default** — `cipi metrics openmetrics on --allow=<IP or CIDR>[,…] [--port=9273]`, `off`, `token [--show]` (rotates), `status`. The collector writes the latest values in Prometheus text format every minute (`cipi_host_cpu_percent`, `cipi_app_requests_per_minute{app="…"}`, `cipi_app_healthcheck_up`, …); this serves them with nginx on their own port, behind an IP allowlist (required; `0.0.0.0/0` refused), a bearer token, and UFW rules for the listed addresses only. Plain HTTP: the command says so and points to a private network or a tunnel. Not reachable through the panel's API: it opens a port.
- **`cipi basicauth agent <app> [public|protected|status]`** — see Changed.
- `cipi help metrics`, tab-completion for `cipi metrics` and `cipi basicauth agent`.
- **Panel API sudoers:** `cipi metrics overview|status|show|uptime|events|retention|probe|enable|disable|heartbeat *` and `cipi basicauth agent *`. Not `openmetrics` (a port and firewall rules), `prune` or `reset`. The routes that use them come with cipi/api 1.41.0 (`GET /api/metrics`, `/api/metrics/series`, `/api/metrics/uptime`, `/api/metrics/events`, `GET|PUT /api/metrics/settings`, `PUT|DELETE /api/metrics/heartbeat`, `POST /api/metrics/heartbeat/test`, `GET /api/apps/{name}/metrics`, and six MCP tools), and the charts with cipi/gui 4.3.0.

### Changed

- **Basic auth leaves cipi/agent out.** With `cipi basicauth enable`, every route of the app asked for the site's password, the agent's included — so a Git provider's push webhook got `401` and no deploy started, and an MCP client could not connect. Those routes authenticate themselves (`CIPI_WEBHOOK_TOKEN`, `CIPI_HEALTH_TOKEN`, `CIPI_MCP_TOKEN`, `CIPI_ANONYMIZER_TOKEN`, signed download URLs). Now, while basic auth is on and **the live release has `vendor/cipi/agent`**, the vhost gives the agent prefix — `CIPI_ROUTE_PREFIX` from `shared/.env`, `cipi` by default — a location of its own without `auth_basic`: `location ^~ /cipi/`, trailing slash included, so `/cipi-admin` or `/cipix` stay protected. PHP-FPM apps hand it to the pool as `/index.php` inside that location (`rewrite … break`: no second location lookup, so the protected `\.php$` location never applies); Octane apps proxy it to Octane.
  - **Checked after every deploy** (`deploy_post_release_verify`, as root): a release that adds the agent, removes it or changes `CIPI_ROUTE_PREFIX` rewrites the vhost; one that changes nothing leaves it alone. The vhost carries a marker comment (`cipi-agent-public:/cipi/`) that the check reads.
  - Not for custom or Node apps, not when a `cipi proxy` already owns that prefix, not for a prefix that is not plain path segments.
  - `cipi basicauth agent <app> protected` keeps the agent behind basic auth (apps.json `basic_auth_agent`); `public` is the default. `cipi basicauth status` and `enable` say what is left out.
- `cipi health set` points to the history (`cipi metrics uptime <app>`).
- `cipi monitor` records every change of state of a check as an event, alerting or not.

### Migration

`lib/migrations/5.11.0.sh`: installs the `sqlite3` CLI when missing (apt; a server where apt cannot gets a warning and collects nothing until it is installed), the collector, its directory and cron; rewrites the panel's sudoers (validated with `visudo`, the previous file put back otherwise); and, for each app with basic auth whose live release has cipi/agent, rewrites its vhost once so that the agent's routes are left out — saying so per app, with the command that undoes it. Nginx is reloaded only when a vhost changed. Nothing else restarts.

### Notes

- It records; it does not page. Alerts stay with `cipi monitor` and `cipi health`, and go where `cipi notification` sends them.
- The collector costs about 0.2 s of CPU a minute on a server with a few apps (it reads `/proc`, one `ps`, the new bytes of each access log, one `supervisorctl status`, one SQLite transaction).
- CPU of an app is the app user's processes. PHP-FPM masters run as root and are not counted; FrankenPHP (Octane) and Node processes are the app user's and are.
- Memory of an app is the sum of the resident sets of its processes: pages that PHP-FPM children share are counted once per child, so it is an upper bound.
- Requests and 5xx come from the access log Cipi gives the app's vhost; a request nginx answers itself (a redirect of `cipi redirect`, a `cipi proxy`) is counted too.

## [5.10.0] — 2026-11-22

An Octane app answers on the PHP built into its FrankenPHP binary, and until now that binary was nobody's: Laravel Octane downloads `releases/latest` of FrankenPHP into the project whenever it finds none there, `octane:install` puts `frankenphp` in `.gitignore`, and Deployer starts every release from a fresh checkout. So **every deploy of an Octane app downloaded whatever FrankenPHP GitHub had that minute** — a new PHP minor included, the day FrankenPHP's static builds move to it — and the deploy that did it could be a webhook at any hour. Nothing at night touched the binary; the deploys did. And the fix `cipi php upgrade` printed for a vulnerable build (`php artisan octane:install --server=frankenphp`, then a restart) did not work: `octane:install` keeps a binary that is already there.

This release makes the binary Cipi's, adds JIT per app, fixes two bugs of a freshly installed server (every deploy failing on Deployer 6, `cipi gui` failing at SSL), and turns `cipi smtp` into `cipi notification`: one command for every channel a notification can go to — SMTP, Resend, Amazon SES, Slack, Discord, Mattermost, Google Chat, Telegram, ntfy, Pushover and signed webhooks.

### Added

- **FrankenPHP builds, pinned per Octane app** (`lib/frankenphp.sh`). Builds live in `/opt/cipi-frankenphp/builds/<id>/` (root's, `0755`, never rewritten), each with the FrankenPHP and PHP versions inside it, its SHA-256 and where it came from; an app's pin is the symlink `/opt/cipi-frankenphp/apps/<app>`. Outside `/opt/cipi` on purpose: `cipi self-update` copies that tree into a backup on every run, and a build is about 100 MB.
  - `cipi frankenphp [status] [--json]` — each Octane app's build, the PHP inside, patched / vulnerable / not the app's PHP minor / not pinned, and whether the running binary is still an older one (restart pending).
  - `cipi frankenphp upgrade <app>|--all [--to=<build>] [--no-fetch] [--yes]` — the newest build on **the app's own PHP minor** (apps.json `php`) and FrankenPHP major, downloaded first when GitHub has a newer release; the download is checked against the SHA-256 digest GitHub publishes for the asset and the binary is asked its versions as `nobody`. Octane is restarted, has to answer on its port within 30 seconds, and the previous build is put back when it does not.
  - `cipi frankenphp use <app> <build> [--no-restart] [--force]` — refused, unless `--force`, for a build on another PHP minor than the app's, or below the FrankenPHP the live release's `laravel/octane` asks for (Octane would replace it with the latest download at start).
  - `cipi frankenphp import <binary>` — a build made elsewhere. **The way to run several PHP minors:** GitHub's static binaries carry one PHP minor at a time (the newest); a build on another one comes from FrankenPHP's static builder (`PHP_VERSION=8.5`). Apps on 8.5 and on 8.6 then run different builds on the same server.
  - `cipi frankenphp adopt <app>`, `fetch [<version>]`, `remove <build>`, `prune`.
  - **A binary that comes out of an app's release is that app's only.** `adopt` copies it into the store (read as the app user, probed as the app user); it is never offered to, or `use`d for, another app: the app user could have put anything there.
- **`cipi app jit <app> [on|off|status] [--mode=tracing|function] [--buffer=128M] [--json]`**, for PHP-FPM and Octane apps (not Node apps, not PHP before 8.0). Before anything is written, the PHP that will run the app is asked to start with JIT in that mode — its CLI for PHP-FPM, the FrankenPHP binary (`php-cli`) for Octane — so an extension that disables JIT (Xdebug, pcov) or a build without it is refused there. After the restart PHP-FPM has to be active, or Octane answering on its port; otherwise the previous setting is put back and restarted. Stored in apps.json as `jit`, so every later pool rewrite keeps it.
  - **PHP-FPM:** one FPM per PHP version serves all its pools, and the JIT buffer is shared memory its master maps at start (`opcache.jit_buffer_size` is `PHP_INI_SYSTEM`); PHP 8.4 starts with `opcache.jit = disable`, which a pool cannot undo. So while an app on version X has JIT, X's FPM gets `conf.d/99-zz-cipi-jit.ini` — `opcache.jit = off` (startable, off) and the largest buffer asked for — and only that app's pool gets `php_admin_value[opcache.jit]`. Every other pool keeps JIT off. The file goes with the last app that turns JIT off. A value set with `cipi ini set` wins: an `opcache.jit` of its own is left alone, a larger buffer is kept, and `opcache.jit = disable` makes `cipi app jit … on` refuse with the command that undoes it. Turning JIT on or off restarts that PHP's FPM, as `cipi ini set` does.
  - **Octane:** FrankenPHP is one process per app, so the app gets its own ini directory, `/etc/php/cipi-octane-apps/<app>/`, at the end of `PHP_INI_SCAN_DIR`, with both settings.
  - `cipi app convert` turns JIT off (it was checked for the other runtime) and says so. `cipi app edit --php` and `cipi app delete` keep the server-wide file in step.
  - What JIT gains depends on the app: CPU-bound PHP gains, a request that waits on the database or an API gains little. Measure it on yours.
- **`cipi autoupdate` has a `frankenphp` component** (nightly, 04:20, on unless switched off: `cipi autoupdate off frankenphp`): `cipi frankenphp upgrade --all` within each app's PHP minor and FrankenPHP major, with the same check and the same way back. A release on another PHP minor, or a new FrankenPHP major, is announced once per app (trigger `frankenphp_available`) and never applied by itself. Skipped for the night while a deploy is running.
- **Notification triggers** `frankenphp_upgrade`, `frankenphp_available`, `app_jit`.
- **`cipi pending`** lists an Octane app whose build carries a PHP below the security floor (critical), a build not on the app's PHP minor, a binary Octane downloaded that is not pinned yet, and an Octane still running an older binary than its pin.
- **Panel API sudoers:** `cipi app jit *`, `cipi frankenphp status [*]`, `cipi frankenphp upgrade *`. Not `import` (a path on the server) nor `use` (whose `--force` skips the PHP-minor check). The routes that use them come with cipi/api 1.40.0 (`GET|PUT /api/apps/{name}/jit`, `GET /api/frankenphp`, `POST /api/frankenphp/upgrade`, and the matching MCP tools).
- `cipi help frankenphp`, tab-completion for `cipi frankenphp` and `cipi app jit`.

- **`cipi notification`** — where notifications go, in one place. Every trigger (`cipi notification triggers`) reaches every enabled channel:
  - `cipi notification [status] [--json]` — SMTP and every other channel, enabled or not, and how many triggers are on. `--json` never contains a secret: an API key, token, AWS secret key or webhook secret is reported as `<name>_set: true`, a webhook URL down to its host.
  - `cipi notification add <type> <id> …`, `remove|enable|disable|test <id>` (`test all`), `triggers [list|enable|disable|enable-all|disable-all|reset]`.
  - **`smtp`** — the SMTP server, as before: `cipi notification add smtp --host= --user= --password= --from= --to=` is `cipi smtp configure`, and the channel is the `/etc/cipi/smtp.json` the server already has. **Nothing to redo on an existing server.**
  - **`resend`** (new) — email through the [Resend](https://resend.com) API: `--api-key=re_… --from= --to=a@x,b@y`. The key goes to curl on stdin, not on its command line.
  - **`ses`** (new) — email through Amazon SES, API v2 (`SendEmail`), with the request signed with AWS Signature Version 4 by Cipi itself (openssl; no AWS CLI): `--region= --access-key= --secret-key= --from= --to=`. The IAM user needs `ses:SendEmail` only; while the account is in SES's sandbox the recipients must be verified too. The secret key is used to sign and never sent.
  - **`mattermost`**, **`googlechat`** (new, incoming-webhook URL) and **`pushover`** (new, `--token=<app> --user=<user key>`; an urgent trigger is sent at priority 1). `slack`, `discord`, `telegram`, `ntfy` as before.
  - **`webhook`** takes `--secret=`: the JSON body is then signed, `X-Cipi-Signature: sha256=<HMAC-SHA256 of the body, hex>`, so the receiver can tell the request comes from this server. http:// is accepted for `webhook` and `ntfy` (an internal receiver), https:// is required for the chat webhooks.
  - A secret left out of the command line is asked for on a terminal, without echo. All channels are kept in `alerts.json`, encrypted by the vault, as the chat channels already were.
  - `cipi notifications` (the older name, with its `list`, `enable|disable <trigger>`, `channel …`) and `cipi smtp …` keep working, and so does the panel's SMTP page: its sudoers rules are the same. `enable|disable <name>` toggles a channel when `<name>` is one, a trigger otherwise.

### Changed

- **The Octane recipe links the pinned build into each release** (`cipi:frankenphp`, the first task after `deploy:vendors`, run as the app user by `/usr/local/bin/cipi-frankenphp-link`): `<release>/frankenphp → /opt/cipi-frankenphp/apps/<app>/frankenphp`. Octane finds it and downloads nothing; every release — the live one and the ones a rollback goes back to — follows the pin, and releases no longer carry a 100 MB copy each. When the release's `laravel/octane` asks for a newer FrankenPHP than the pin, the deploy stops there, before the migrations and with the live release untouched, and says what to run. An app without a pin is deployed as before (Octane downloads), and `cipi deploy` then pins the binary Octane downloaded, the nightly run too.
- **The Octane Supervisor program** puts the live release first on `PATH` (Octane looks for `frankenphp` on `PATH` before the project, so a FrankenPHP installed on the system would win over the pin) and adds the app's own ini directory to `PHP_INI_SCAN_DIR`. Written whenever the program is rewritten (`cipi frankenphp use|upgrade`, `cipi app jit`, `cipi app limits`, convert); the migration does not rewrite running programs.
- **`cipi app create --octane` and `cipi app convert --to=octane`** pin the newest build on the app's PHP that the server already has (no download); `cipi app clone` gives the copy the source's build when that build may go to another app.
- **`cipi app edit <octane app> --php=X.Y`** warns when the pinned build carries another PHP, with the command that moves it.
- `cipi ini set opcache.jit … --app=` and `opcache.jit_buffer_size … --app=` point to `cipi app jit`: a pool line alone cannot make JIT startable, and a per-app buffer size is not written to the pool (it never had an effect there).

### Fixed

- **Every deploy of a new server failed with "Task `deploy:publish` not found"** ([#519](https://github.com/cipi-sh/cipi/issues/519), reported by batv45). `setup.sh` downloaded `https://deployer.org/deployer.phar`, which now serves **Deployer 6.8.0**; Cipi's recipes are written for Deployer 8, and Deployer 6 has no `deploy:publish`. The installer printed the version without checking it, and the deploy-time check only acted on Deployer 8 and later. Now:
  - Deployer comes from its GitHub release, **pinned to 8.0.5** and checked against the SHA-256 GitHub publishes for `deployer.phar`, then asked its version before it is installed (`lib/deployer-install.sh`, `cipi_deployer_install`). A download that does not match, or a phar that is not Deployer 8, is not installed.
  - `setup.sh` stops when it cannot install it, instead of finishing a server that cannot deploy.
  - `cipi deploy` stops on Deployer 6 with what to run, instead of the task error.
- **`cipi gui <domain>` failed at its SSL step** ([#520](https://github.com/cipi-sh/cipi/issues/520), reported by batv45): the panel's vhost included `snippets/fastcgi-php.conf`, which Ubuntu's `nginx-common` ships and the nginx.org packages — Cipi's since 5.9.1 — do not, so `nginx -t` refused the vhost. It now has the lines the app and API vhosts use (`try_files $uri =404;`, `include fastcgi_params;`, an explicit `SCRIPT_FILENAME`).
- **`cipi php upgrade` advised a fix that did nothing** for a vulnerable FrankenPHP build (`octane:install` keeps an existing binary). It now names `cipi frankenphp upgrade <app>`, shows the build each app is pinned to and a pending restart.

### Migration 5.10.0

1. Installs `/usr/local/bin/cipi-frankenphp-link` and creates `/opt/cipi-frankenphp` (the `cipi self-update` that runs the migration may be the old one, which does not know the helper).
2. Pins, for each Octane app, the FrankenPHP binary in its live release: the one it runs now. Same bytes: **nothing restarts and no app changes PHP.** An app with no binary there gets one at its next deploy.
3. Adds the `cipi:frankenphp` hook and task to each Octane app's `deploy.php` in place, the rest of the file as it is; a `deploy.php` without the lines of Cipi's recipe is left alone, with a warning.
4. Rewrites the panel's sudoers where a panel is installed, checked with `visudo` and put back if refused.
5. **Deployer:** a server whose `/usr/local/bin/dep` is not Deployer 8 gets 8.0.5, the same way. **Deployer 7 is kept** where an app still runs PHP older than 8.3, which Deployer 8 cannot run: the migration names those apps; after `cipi app edit <app> --php=8.3` the upgrade is `source /opt/cipi/lib/deployer-install.sh && cipi_deployer_install`. A download that fails leaves the current `dep` in place, with a warning.
6. **The panel's vhost:** one that includes `snippets/fastcgi-php.conf` gets the same line instead — on a server moved to nginx.org by migration 5.9.1 the snippet may be gone, and the next reload would fail. `nginx -t`, then a reload; the previous file is put back if nginx refuses the new one.

JIT stays off for every app. The notification configuration is not touched: `smtp.json` is the SMTP channel, the chat channels of `alerts.json` are channels of `cipi notification` as they are.

### Verification

`tests/verify-5.10.0.sh` (179 checks) runs the real libraries, the link helper and the migration under `set -euo pipefail` against a fake root, with Supervisor, systemd, curl/GitHub, runuser, PHP and PHP-FPM as stubs that keep state and FrankenPHP binaries as scripts that answer `-v`, `build-info` and `php-cli` as the real one does. The notification channels are checked against a curl that records every request: the Resend request (key on stdin, body), the SES request (its SigV4 signature recomputed in the test, and the key derivation against AWS's own published test vector), the webhook signature, Pushover's form, one request per enabled channel and none for a disabled one. The Deployer installer runs against a stubbed download (wrong checksum, a Deployer 6 phar with a matching checksum, a failed download, the pinned one), with the deploy guard and both migration steps (Deployer 6 → 8, Deployer 7 kept for an app on PHP 7.4 and upgraded without one, the vhost rewritten and put back when `nginx -t` fails). **Not verified on a real server before this release:** the real Deployer download (the SHA-256 is the one GitHub's release API publishes for v8.0.5); delivery to the real Resend, SES, Pushover, Mattermost and Google Chat endpoints; a real FrankenPHP static binary (its `-v` and `php-cli` output, JIT under its ZTS build), PHP's own acceptance of `opcache.jit` set per FPM pool after `opcache.jit = off` at startup, Supervisor's `update` on a rewritten program, and GitHub's asset digests. The verify scripts of 5.7.1 and 5.9.0 pin the old Octane `environment=` line and the old list of autoupdate components, and fail on those checks now.

---

## [5.9.1] — 2026-11-19

nginx 1.31.9 (18 November) is a security release with ten CVEs. On 19 November the PHP project released PHP 8.6.0, and security releases of every other supported branch with it: 8.2.36, 8.3.37, 8.4.28 and 8.5.13. This release is about all three.

Two of the nginx CVEs were reported to us by name, CVE-2026-123007 and CVE-2026-123633. Both are in nginx, not in PHP, and both are in its HTTP/2 code: a memory corruption in flow control (1.9.5–1.31.8) and a use-after-free while proxying with `worker_connections` exhausted (1.19.7–1.31.8). **A server as Cipi 4 or 5 sets it up cannot be reached by either**: Cipi's vhosts are `listen 443 ssl;`, it never writes `http2 on;`, and nginx has HTTP/2 off by default since 1.25.1. They apply where someone turned HTTP/2 on by hand, on a vhost Cipi 3 wrote (`listen 443 ssl http2`) — and on servers that followed the pull-request preview workflow in our own documentation, which patched the vhost with that same line until today.

That is not the end of it, because two others in the same release need nothing but a stock Cipi server: CVE-2026-118899, an endless loop while reading a request body over TLS 1.3 (a worker stuck at 100% CPU per request, on any HTTPS vhost; 1.13.0–1.31.8), and CVE-2026-125283, a buffer overflow with `try_files` under an `alias` — which is exactly what the panel API vhost had for `/api-docs`. The remaining six are in parts Cipi does not use (resolver, HTTP/3, mail, stream, PROXY protocol v2). So every server needs nginx 1.31.9, whatever its HTTP/2 setting.

Looking at how servers would get it turned up a mistake of ours. Since 4.5.9 Cipi runs nginx from nginx.org's mainline repository: that is what the README says, what `cipi autoupdate` follows every night, and what migration 4.5.9 moved existing servers to. But `setup.sh` lost that on 10 June (4.6.5), when it was restored from an older copy after an empty commit: **every server installed from 4.6.5 to 5.9.0 runs the Ubuntu archive's nginx** (1.24.0 on 24.04) with the headers-more module, and without `max_headers`, the HTTP/2-bomb limit 4.5.9 was about. On those servers nginx is also excluded from `unattended-upgrades` (Cipi's own blacklist, meant for the nginx.org package), so it got Ubuntu's security updates from nobody; and the nightly `cipi autoupdate` run for nginx, which since 5.9.0 adds the nginx.org repository and asks apt to upgrade the installed packages, cannot be counted on to do it either: nginx.org's `nginx` declares a conflict with Ubuntu's `nginx-common`, and that run asks apt to upgrade both at once (we read this from the packages' metadata; we did not reproduce the nightly run on such a server). Ubuntu has published fixed packages for these CVEs (`1.24.0-2ubuntu7.20` on 24.04, `1.28.3-2ubuntu1.13` on 26.04); those servers did not get them.

### Security

- **nginx 1.31.9 or newer, on every server, from nginx.org mainline.** Migration 5.9.1 upgrades the package where the server is already on nginx.org, and moves the server there where it is on the Ubuntu archive's build: one apt transaction (nginx.org's `nginx` in, `libnginx-mod-http-headers-more-filter` out), simulated first — if apt cannot do all of it nothing is removed and nginx stays as it is, with a warning. The move is also refused before anything is touched when the installed nginx already fails `nginx -t`, or when a file other than `nginx.conf` uses a headers-more directive (`more_set_headers` and the like, which nginx.org's build does not have): in both cases the new binary would not start, and the warning names the files. `nginx.conf` is adapted in place and keeps everything else in it (the `modules-enabled` include and the headers-more directive go, `max_headers 1000;` comes in); a copy of the previous file stays beside it as `nginx.conf.cipi-<timestamp>.bak`. Only if nginx refuses the adapted file is it replaced by Cipi's own.
- **The binary that answers requests is the one just installed.** The nginx.org package asks the running master to start the new binary and, when that fails, prints a line and exits 0; when it works, old workers stay for as long as one of their connections is open — hours, with a WebSocket. Either way the fix is on disk and not in memory. After an nginx upgrade Cipi now waits a few seconds and looks at `/proc/<pid>/exe` of every nginx process: if one still runs a deleted binary, nginx is restarted instead of reloaded (connections are dropped for well under a second). This is in the migration, in `cipi nginx upgrade`, and in the nightly `cipi autoupdate`.
- **`cipi nginx upgrade` (and the nightly run) on the Ubuntu archive's nginx moves it to nginx.org mainline**, the same way the migration does, instead of failing on a package set apt cannot upgrade. Asked first when run by hand.
- **`setup.sh` installs nginx from nginx.org mainline again**, with `max_headers`, and stops if apt hands it the archive's package anyway. A test now compares the `nginx.conf` of `setup.sh` with the one in `lib/nginx.sh`, so the two cannot drift apart unnoticed a second time.
- **The panel API vhost serves `/api-docs` without `alias`.** The server's `root` already is that directory, so the `alias` did nothing but put `try_files` under one (CVE-2026-125283). The migration removes the line from an installed vhost when it is the one Cipi wrote, tests with `nginx -t`, and puts the file back if nginx refuses it.
- **`cipi pending` knows about nginx**: below `nginx_security_floor` (1.31.9; critical), on the Ubuntu archive's build (warning, with the command that fixes it), or upgraded on disk with the old binary still running (critical). The floor is one line in `lib/common.sh`, like PHP's, Composer's and Node's.
- **`cipi nginx security`** prints the same for a person: patch level, whether the running binary is the installed one, and every configuration file that turns HTTP/2 on. The migration prints the HTTP/2 line too, so the output of `cipi self-update` says whether CVE-2026-123007 and CVE-2026-123633 could reach that server.
- **A failed download of the nginx.org signing key no longer empties the keyring.** The key was piped straight into the keyring file on every nightly run; a network error left a zero-byte keyring and apt refused the repository until the next successful run. It is written to a temporary file and moved into place only when it is not empty.
- **PHP security release of 19 November: 8.2.36, 8.3.37, 8.4.28, 8.5.13.** `php_security_floor` is raised to them. 8.6.0, released the same day, carries the same fixes and is the floor of its branch. The migration runs `cipi php upgrade`, which installs them from the repository and restarts PHP-FPM; that afternoon packages.sury.org — the repository Cipi sets up first — had all four, the Launchpad PPA and the Ubuntu archive not yet. From this release on `cipi php list`, the nightly `cipi php upgrade` and `cipi pending` report anything older as vulnerable. What is fixed, and where a Cipi server stood before the update:
  - **CVE-2026-129289**, PHP-FPM request smuggling through an unread request body (critical: code execution without authentication). It needs a front end that reuses its FastCGI connection. Cipi's vhosts never set `fastcgi_keep_conn`, so nginx closes the connection after every request and the attack as published does not reach them. A vhost written by hand with `fastcgi_keep_conn on` is exposed until PHP is updated: `nginx -T | grep fastcgi_keep_conn`.
  - **CVE-2026-129291**, use-after-free in the PHP-FPM master: from code running in a worker to the master's user, root. It needs `catch_workers_output`, which the pools of the panel API and of the GUI set and the app pools do not, so someone would first have to run code as the user of one of those two pools. The update fixes it; the setting stays, it is what puts a killed worker's last words in the journal.
  - **CVE-2026-126714** and **CVE-2026-115560**, sessions (code execution through a session file overwritten halfway, or read back with another serializer). Both name upload progress as the way in, and that is off in every pool since 5.6.3 and in every Octane app since 5.7.1. The first also applies to an app that keeps untrusted data in PHP's own file sessions; Laravel's session drivers do not use that handler.
  - **CVE-2026-129474**, use-after-free while collecting the backtrace of a fatal error (8.5 and later, code execution; the advisory names Laravel facades as a path that reaches it). It needs `fatal_error_backtraces` on, and that is off in every pool since 5.6.3 and in every Octane app since 5.7.1.
  - **CVE-2026-129496**, use-after-free of the timezone cache (code execution). It needs PHP to write a diagnostic to its error log while starting — a configuration error, a deprecated setting — and that log to be a file, which it is in every Cipi pool. Cipi's own configuration is not known to produce such a diagnostic, an ini setting added by hand can; nothing in Cipi closes this one, the update does.
  - **CVE-2026-129292**, script injection in the full HTML view of the PHP-FPM status page. The panel API pool has a status page; nginx answers it to 127.0.0.1 only, and `cipi api status` reads the short text view with curl: nothing on the server renders the full one as HTML.
  - Also fixed: CVE-2026-129538 (php-cgi, which Cipi does not use), CVE-2026-128090 (PHAR signatures), CVE-2026-129501 (DOM, 8.4 and later), CVE-2026-15353 and CVE-2026-129506 (SOAP), CVE-2026-129481 (session shutdown, 8.3 and later), CVE-2026-129182 (the last fatal error's backtrace, 8.5 and later), CVE-2026-128064 and CVE-2026-127960 (the https/ftps and http stream wrappers), and in 8.5 and 8.6 CVE-2026-48841 and CVE-2026-129438 (URI).
  - Not reached by apt: an Octane app runs the PHP inside its FrankenPHP binary. `cipi php upgrade` lists each one with its PHP and calls it vulnerable until the app has a FrankenPHP build on a fixed release. And PHP 8.1 and older get none of these fixes.

### Added

- **PHP 8.6.** `cipi php install 8.6`, `cipi php switch 8.6`, `cipi app create --php=8.6`, `cipi app edit <app> --php=8.6`, `php: "8.6"` in `.cipi.yml`; `cipi php list --json` offers it as installable, `cipi status`, `cipi service`, `cipi ini` and the panel pools know the version.
- **A new server is installed with PHP 8.6; an existing one keeps the PHP it has.** `setup.sh` installed 8.5. It now installs 8.6 and makes it the server's PHP (the `php` command, the panel's pools) — when the repository has a release of it with every extension Cipi installs. For as long as it has a release candidate, or no `php8.6-redis`, `-memcached` or `-imagick` yet (on the afternoon of the release: packages.sury.org has 8.6.0 and none of the three; the Launchpad PPA still has a release candidate), the installer gives the server 8.5 as before and says why on its last screen, with the two commands that move it later (`cipi php install 8.6`, `cipi php switch 8.6`). A release candidate, or a server whose apps cannot reach Valkey because phpredis is missing, is not something to get by default. On a server that is already installed nothing changes: the migration does not install 8.6 (it says so), and `cipi php install 8.6` adds the version without making it the server's — it also puts the `php` command back where it was on a server whose alternative had been left on automatic, where apt would have handed it to 8.6.
- **An app is not put on a PHP that is still waiting for extensions.** `cipi php install 8.6` installs the version without the extensions the repository does not have yet and said so; nothing then stopped `cipi app edit <app> --php=8.6`, and an app that keeps cache, sessions or queues in Redis answered 500 on a PHP without the `redis` extension. Now `cipi app create` and `cipi app edit --php` refuse such a version, name what is missing and show how to go on: `--force`, for an app that uses none of them. In `cipi app edit` the check comes before anything else in the command is applied, a `--domain` included. `cipi app clone` follows, since it creates the copy on the source's PHP. In cipi.yml, `php:` on such a version is a blocker of the plan, as a version that is not installed already was, and the message gives the `cipi app edit … --force` command. A Node app is let through: its PHP only runs Deployer and the webhook receiver. The panel gets the same refusal as the failed job's output; it has no way to send `--force`, which is a decision for the command line. The rule ends by itself: when `cipi php upgrade` has installed the extensions the list is empty.
- **Legacy PHP (7.4–8.2) is managed where it is still installed.** Since 4.5.4 an app runs on 8.3 or later and the older versions cannot be installed or assigned; a server set up before that can still have them, with apps on them. `cipi php list`, `cipi php remove`, `cipi service` and the panel pools already knew them. Two places did not: `cipi status` listed the running PHP-FPM of 8.3 and later only, and a server-wide `cipi ini set`, `unset` or `reset` wrote 8.3 and later only, so an app still on 8.2 kept the old value of a setting changed "server-wide". Both now cover every installed version. Nothing else changes for them: no install, no assignment, no deploy under Deployer 8. The README said "PHP 7.4 to 8.5" selectable per app, which stopped being true with 4.5.4: it says 8.3 to 8.6.
- **`cipi app create` without `--php` uses the server's PHP** instead of 8.5 written in the code: 8.6 on a server installed with 8.6, 8.5 on the ones installed before, whatever `cipi php switch` chose since. This is what the panel already proposed. With 8.5 hard-coded, an app created without `--php` on a new server would have stopped at "PHP 8.5 not installed". A Node app, which uses PHP only for Deployer and the webhook, takes the same one. `cipi yml example` writes the app's PHP, or the server's, instead of `"8.5"`.
- **A branch that is new in the repository installs without the extensions it does not have yet.** PHP's own packages are published first; redis, memcached and imagick are separate projects and follow later (today packages.sury.org has `php8.6-fpm` and no `php8.6-redis`, `-memcached` or `-imagick`). `cipi php install` used to fail on the first missing package. It now asks apt what it can install, stops only if PHP itself (`fpm`, `common`, `cli`) is missing, installs the rest and writes the missing extensions to `/var/lib/cipi/php-ext-pending`. The daily `cipi php upgrade` installs them as soon as apt has them and restarts that version's FPM; `cipi pending` lists them until then. The install says so in plain words, including what it means: Laravel's default Redis client is the redis extension.
- **An app's `composer.lock` may have to be refreshed before it moves to 8.6.** Not Cipi's doing, but it is the first thing a deploy on 8.6 runs into: every Laravel app depends on `nette/schema` and `nette/utils` (through `league/commonmark`), and their releases before 20 October 2026 declare PHP up to 8.5, so `composer install` refuses the lock. `composer update nette/schema nette/utils` in the project fixes it (1.3.7+ and 4.1.6+). A deploy that fails this way leaves the release that was live in place.
- **A release candidate is called one.** `cipi php list`, `cipi php upgrade` and `cipi pending` show `prerelease` for a PHP whose `PHP_EXTRA_VERSION` is `RC…`, `beta…`, `alpha…` or `-dev`, instead of judging it against the security floor. 8.6's floor is 8.6.0. `cipi php upgrade` moves an installed release candidate to the release when the repository has it.

### Fixed

- **`cipi api <domain>`, `cipi api update`, `cipi api upgrade` and `cipi self-update` restarted PHP-FPM 8.5 by name** after writing the panel's FPM pool, while the pool is written for the system PHP (`cipi php switch`). On a server switched to 8.4 — or 8.6 — the new pool was not loaded until something else restarted that FPM. They restart the FPM of the system PHP.
- `cipi help php` and the message of `cipi service upgrade php` still said the PHP upgrade is weekly; it is daily since 5.6.3.

### Verification

`tests/verify-5.9.1.sh` (167 checks) runs the real libraries and the migration under `set -euo pipefail` against a fake root, with apt, dpkg, nginx, systemctl and `/proc` as stubs that keep state: both kinds of server, apt refusing the move, the installer's choice of PHP with 8.6 released, as a release candidate, without its extensions and absent, an app asked onto a PHP that is waiting for extensions (create, edit, cipi.yml, with and without `--force`, a Node app), a configuration that would not survive it, nginx refusing the adapted file, the old binary staying in memory, a second run. **Not verified on a real Ubuntu server before this release**: that apt resolves the move from the archive's nginx packages to nginx.org's as expected (the code simulates it first and stops if it does not), what the two packages' maintainer scripts do to the running nginx during the swap (the code handles both a stopped nginx and an old binary left running), and Deployer on PHP 8.6. PHP 8.6.0 came out while this release was being prepared, and nothing here was run on it: the workstation had 8.6.0RC5. On that build: the test suites of cipi/gui (228 tests, on Laravel 13 and Livewire 4), cipi/agent (50) and cipi/sdk (112), and for cipi/api — which has no framework test suite — its standalone checks (83) and a syntax check of every file. The new patch levels of 8.2–8.5 were not installed anywhere either: what was checked is that the fixed packages are in the repository and that the floors are compared correctly. PHP 8.6 on the panel API (cipi/api 1.39.2) and in `cipi.yml` from the app's side (cipi/agent 2.1.1) need those releases.

---

## [5.9.0] — 2026-11-16

Two security reports, both verified and both closed in this release. They came in through the private channel in SECURITY.md and had not been shared elsewhere; thanks to the two researchers.

The first: every app user was a member of the `www-data` group, and every PHP-FPM socket on a Cipi server — each app's, the stock `www` pool's, the panel API's and the GUI's — is group `www-data` with mode 0660. So an app user, or code running inside an app (an RCE, a malicious Composer or npm dependency, an SFTP password shared with a freelancer), could open any other app's socket, send it a FastCGI request for a script under `/tmp` (in every pool's `open_basedir`) and run PHP as that app: read its `.env`, its database credentials, its keys. The stock `www` pool runs as `www-data` without `open_basedir`, and `/etc/sudoers.d/cipi-api` — written by `setup.sh` on every server, API installed or not — lets `www-data` run `cipi ssh add`, which appends a key to the `cipi` admin user; from there `sudo cipi credentials` prints the root password. One compromised tenant, the whole server. The membership was never needed: nginx and the panel reach an app the other way round, `www-data` is in each app's group.

The second: every app user may run `cipi-app-notify <app> *` as root through sudo (that is how a failed webhook deploy sends its alert), and the helper compared its exit-code argument with `-eq`. bash evaluates the operand of `-eq` as an arithmetic expression, and an arithmetic expression evaluates array subscripts, command substitutions included: `sudo cipi-app-notify myapp deploy 'BASH_VERSINFO[$(id > /tmp/pwned)]'` ran `id` as root. One command from any app shell to root.

Reviewing the second one turned up the same mistake in one more place. Every `cipi` command reads its options through `parse_args`, which stores `--name=value` with `printf -v "ARG_name"`: bash evaluates an array subscript in the name it is given there too, so an option written `--x[$(id > /tmp/pwned)]` ran `id` — as root, like everything `cipi` does. An app user cannot run `cipi`, with one exception: an app with `cipi yml auto <app> on` has the sudo rule `cipi yml node-sync <app> *` (the Node recipe calls it during a deploy), and that rule lets it pass arguments. Opt-in and per app, but for those apps the same road to root.

Going back over the first report's open points turned up a third problem, not reported by anyone: root wrote in a directory the app user owns. `~/logs` belongs to the app, and three things wrote there as root — nginx (the master opens every `access_log` and `error_log` when it loads its configuration), supervisord (it opens a program's `stdout_logfile` each time it starts it) and Cipi itself, which on every `cipi deploy` ran `mkdir`, `chown <app>:www-data` and `chmod 2775` on `~/logs` and appended to and then `chown`ed `~/logs/deploy.log`. None of them refuses a symlink. Reproduced with Cipi's own code: with `~/logs/deploy.log` a symlink to a root-only file, the next `cipi deploy <app>` run by an admin or by the panel left that file owned by the app user, mode 664 — `/etc/shadow`, say; with `~/logs` itself a symlink, the directory it pointed at became the app's. The same directory was *read* as root too: `cipi app logs` and `cipi-read-app-logs` (the panel's log viewer) printed whatever a symlink called `x.log` pointed at, and the latter also accepted `..` in its pattern.

Then the same question was asked of everything else root does under `/home/<app>` — some eighty places where `cipi` wrote, read, chowned or chmodded a name the app user can replace with a link, in `cipi deploy`, `cipi app env`, `cipi app edit`, `cipi auth`, `cipi git`, `cipi sync`, `cipi yml`, `cipi scan` and the helpers an app user may call through sudo. The answer was the same nearly everywhere, and it is now one rule: **root does not open, create, delete, chown or chmod a path inside the home of an app that exists, and does not run a program on a tree it finds there; it asks the app user to** (`sudo -u`), so a link to a root-only file is a "permission denied" for that user and not a file handed over. Reproduced with the previous code and an unprivileged user, each with one symlink: `~/.deployer/deploy.php` (every `cipi deploy` appends the audit hook and ran `chown`), `~/.deployer/node-build.sh` and `node.json`, `shared/.env` (`cipi app env --set`, which the panel can run), `shared/auth.json`, `shared/cipi-databases.env`, `~/.ssh` and what is in it (`cipi git` key rotation, `cipi deploy --trust-host`), a `cipi.yml` saved into a linked directory, and `.env`, `auth.json` and `shared/storage` on `cipi sync` — the target ended up owned by the app or overwritten; `cipi app env --show`, `cipi auth show`, the deploy key shown by `cipi app show` and the `cipi.yml` parser printed or read what the link pointed at. Most of these run when an admin or the panel runs a command on that app; an app with `cipi yml auto on` can also reach some of them alone, through the sudo rules that setting gives it (`cipi yml apply <app> --yes --auto`, `cipi yml node-sync`) — that path was read in the code, not run end to end.

One of the findings is not a symlink. `cipi app clone`, the Reverb and Meilisearch settings and `cipi sync` copied values *out of an app's `.env`* into a `sed -i "s|^KEY=.*|KEY=<value>|"` run by root. A `|` in the value ends the replacement, and GNU sed's `e` flag runs what follows: a line like `MAIL_PASSWORD=;<command>;|e;s|a|b` in an app's `.env` ran `<command>` as root the next time an admin cloned that app or synced it. Reproduced; the value is now escaped, and the edit is made by the app user.

The second part of the release is what a look at the rest of the stack, and at the security releases of the last months, said was missing. Three places were left where root worked on names it does not control: the panel's two trees, where `cipi api update`, `cipi gui update` and the nightly `cipi self-update` ran Composer as root in a directory `www-data` owns — the user every request to the panel runs as — and so ran, as root, whatever plugin or script that user had put there; the `.env` of those trees, edited by root with `sed`, `>>` and `chown`; and logrotate, which copied, truncated and compressed each app's Laravel and PHP-FPM logs as root inside the app's home. All three now work the way the app homes do: root asks the owner. Then the things nothing looked after: nginx, MariaDB, PostgreSQL and Valkey are kept out of `unattended-upgrades` on purpose and waited for someone to run `cipi … upgrade`, Composer and the Node.js runtimes were never updated on a server once installed, and a kernel update did nothing until a reboot nobody was told about. Cipi now patches the first six every night and says, every morning, what is waiting for a person. And Valkey: one instance and one password for every app meant every app could read the others' cache, sessions and queues; an app now has an instance of its own.

The third part is what people who run Cipi every day asked for, on the command line first — the panel API (1.39.0) and the GUI (4.2.0) are built on these commands.

One of the requests was a bug report: "deploys started by the webhook do not save how long they took". They do — both deploy paths write the same end banner, with the duration, to the deploy log. What loses it is the night: `deploy.log` is rotated daily (`copytruncate`), so the banners of yesterday's runs are in `deploy.log.1` and older ones in `deploy.log.N.gz`, and the panel read `deploy.log` alone. A deploy somebody starts is watched while it runs; one a push starts is looked at the day after, when its banner is no longer in the file. The history is now a command that reads the rotated files too.

What was prepared as 5.8.6 was never published on its own: all of it is here, with one migration (`5.9.0`) and this one entry.

### Security

- **App users are no longer in `www-data`.** `cipi app create` and `cipi sync` create them in `cipi-apps` only; `www-data` still joins each app's group, which is all nginx and the panel need. Migration 5.9.0 removes every app user (members of `cipi-apps`, keys of `apps.json`; nothing else) from `www-data` on installed servers, restarts PHP-FPM — a worker keeps the groups it was forked with — and then what each of those apps has running under supervisor, what every deploy restarts anyway: only what is running, so a program stopped with `cipi worker stop` stays stopped. A Node SSR app is restarted the way a deploy does it, blue/green with no downtime; if the new process does not come up the old one keeps serving and the migration says so (`cipi node restart <app>`). An app whose name `cipi app create` would not give out today (a reserved word) is reported and left as it is. Open SSH/SFTP sessions of app users keep the old membership until they log out.
- **The stock `www` pool socket is 0600** (`setup.sh`, `cipi php install`; the migration adds the line to the placeholder Cipi wrote and leaves a hand-edited `www.conf` alone, with a note). No vhost points at that pool and `www-data` owns the socket, so nothing changes for nginx.
- **`/etc/sudoers.d/cipi-api` exists only while a panel is installed.** `setup.sh` no longer writes it on every server; `cipi api <domain>` and `cipi gui <domain>` write it when they install, `cipi api remove` / `cipi gui remove` drop it with the last panel. The migration removes it from servers with neither. Servers with the API or the GUI keep it as it is: nothing in the panels changes.
- **`cipi-app-notify` validates every argument before it uses one.** The exit code must be 1–3 digits and is compared as a string, never with `-eq` or `(( ))`; the label a short word; the app name app-shaped and, when called through sudo, the caller's own; the log file a regular file that resolves under `/home/<app>/` or `/var/log/cipi-apps/<app>/` (symlinks followed — a link to `/etc/shadow` is "no log", not a read as root) and is read as the app user; the free text bounded to 4 KB and stripped of control characters. The environment of a sudo caller is ignored. Legitimate calls (`cipi-app-deploy`, with `deploy`, `deploy-ok`, a numeric status, the app's own `logs/deploy.log`) are unchanged. No migration: self-update installs the new helper before anything else.
- **An option name is a name.** `parse_args` accepts letters, digits, `-` and `_` in the name of an option and ignores anything else, so nothing a caller writes before the `=` reaches `printf -v` as an expression. Values were never evaluated and still are not. Every real option (`--force`, `--per-page=20`, `--301`, `--set=KEY=a=b`, quoted values from the panel API) parses as before. No migration: self-update installs `common.sh` before anything else.
- **Root builds and backs up in private directories.** `cipi self-update` cloned into `/tmp/cipi-update-$$` after removing it: a local user who recreated the empty directory in between owned the tree root copies over `/opt/cipi`. `cipi api <domain>` and `cipi api upgrade` built in `/tmp/cipi-api-build` and backed the panel `.env` and token database up to `/tmp/cipi-api-backup-<epoch>`, the GUI's upgrade to `/var/tmp/cipi-gui-backup-<epoch>`. All of them are `mktemp -d` now, mode 0700; `cipi api remove` and `cipi gui remove` clean the new names as well as the old. So is the directory `cipi gui` copies its bundled package into (`/tmp/cipi-gui-pkg-$$`, the line the first report pointed at), and the one `cipi sync export` stages in: that was `/tmp/cipi-sync-<time>`, world-readable for as long as the export ran, with every exported app's `.env`, the decrypted `apps.json`, `databases.json`, `smtp.json` and the database dumps in it.
- **What root writes for an app is no longer in the app's home.** nginx access and error logs, the logs of supervisor programs (queue workers, Horizon, Octane, Reverb, the two Node slots) and `deploy.log` are in `/var/log/cipi-apps/<app>/`: a directory of root's (`root:<app>`, 0750) that the app user reads and cannot write, so nothing in it can be swapped for a symlink. `deploy.log`, which both `cipi deploy` (root) and a webhook deploy (the app user) append to, is a file the app user owns inside that directory. `~/logs` stays the app's, with a symlink per moved log — made by the app user, not by root — so `~/logs/nginx-access.log`, `tail -f ~/logs/worker-default.log`, the paths in the docs and in your own scripts keep working; the app's own logs (`php-fpm-error.log`, `cron.log`) do not move. The app's PHP pool gets `/var/log/cipi-apps/<app>/` in `open_basedir`, so code that reads `~/logs` from PHP (cipi/agent) still can. logrotate, CrowdSec's acquisition, the 5xx monitor and the compliance report follow the logs.
- **Migration 5.9.0 moves every app, and puts back what a service refuses.** Vhosts: `nginx -t` first (a configuration that already fails is not touched), the edit, `nginx -t` again, one reload — refused, every vhost goes back byte for byte and nginx is not reloaded. Supervisor: the program files are edited and re-read; a running program is restarted once on its new configuration, a stopped one is not started (its new configuration is applied, and it starts, with the next deploy on the server). Node SSR apps are switched blue/green. PHP-FPM is tested before its restart, and a pool whose `open_basedir` someone rewrote is left alone. The log files from before the move stay in `~/logs` as `<name>.old`, with their old rotations: delete them when you no longer need them; `deploy.log` starts from the last lines of the old one, so the deploy history in the panel is still there. A copy of every file edited is in `/var/lib/cipi/app-logs-backup/<time>/`. Whatever could not be moved is listed at the end and keeps working where it was; `cipi app fix-permissions [app]` runs the move again.
- **Root does not follow a link in an app's home when it restores permissions.** `cipi app fix-permissions` and every `cipi deploy` ran plain `chown` and `chmod` on names under the home (`~/.ssh/*.pub`, `shared/.env`, `shared/storage/*`, `~/logs`): a symlink of that name aimed them at any file. Ownership is now `chown -h -R` on the home, which walks the tree by descriptor and changes a link, never what it points at, and every `chmod` and `setfacl` inside the home is done as the app user. Log files root left in `~/logs` and `shared/storage/logs` are handed back from *inside* that directory (`cd`, then `chown -h -R --from=root .`) and only when its physical path is the one its name says: with `shared` or `shared/storage` a link, the name alone led somewhere else.
- **Root does not write, read or change a file inside an existing app's home; the app user does.** New helpers in `lib/common.sh` (`app_as`, `app_read`, `app_write`, `app_append`, `app_sed`, `app_rm`, `app_mkdir`, `app_call`) run the operation with `sudo -u <app>`, and everything that touched a home goes through them: `deploy.php` (generated, the audit hook, `cipi app edit --branch/--repository/--php`, `cipi auth`), `~/.deployer/node-build.sh` and `node.json`, `~/.cipi/webhook.json`, `shared/.env` (`cipi app env` including the editor, `--show` and `--json`; domain, SSL, environment, branch, PHP version, database and Valkey password, webhook token, Octane, Reverb, Meilisearch), `shared/auth.json`, `shared/cipi-databases.env`, `~/.ssh` (deploy key and its rotation, `authorized_keys`, `known_hosts`, `config`, the CodeCommit key), `~/.bashrc`, the deploy lock, a generated `cipi.yml`. A file that exists keeps its inode and its mode, as before; a new one gets the mode it always got. What root still does itself is on names an app cannot swap — `/home/<app>` — or follows nothing: `chown -h -R`, `rm -rf`, a test. A file or directory root left as `root:root` inside a home in the past is handed back whole (`chown -h -R` on the top-level entry) the first time it is in the way. Not changed: `cipi app create` and `cipi sync import` of a new app, where nobody can be that user before the command has finished.
- **A value from an app's `.env` is data, never part of a command.** The functions that set a key (`cipi app clone`, Reverb, Octane, Meilisearch, `cipi sync`) escape `\`, `&` and `|` before sed sees the value, run as the app user, and `cipi sync` rebuilds the `.env` with awk reading the kept `DB_*` values from the environment. Before, such a value ran as a command of root's (above).
- **`cipi sync` reads and writes an existing app as that app's user.** `export` copied `.env`, `auth.json`, `deploy.php` and the SSH files with `cp`, which follows a link: any root-only file could be carried into the archive. The files are now read by the app user (same content, same modes in the archive), `shared/storage` is archived and unpacked by the app user, and an update writes `.env`, `auth.json` and `deploy.php` through the helpers. The passphrase reaches `openssl` through its environment (`-pass env:`), no longer on a command line every local user can read in `ps`; archives made either way open with either.
- **git reads a release as the app user.** Root's git refuses a repository owned by someone else, because its configuration is the owner's; `cipi-deploy-audit`, which any app user may run through sudo, turned that check off (`git -c safe.directory='*'`) to read a custom app's commit. No way to abuse the one command it ran was found, and it is gone all the same: the helper reads the commit, `REVISION` and Deployer's `releases_log` as the app user, and so do `cipi deploy --releases` and the deploy notifications.
- **`cipi scan` hashes a tree inside the app's home, or none.** `current` and `htdocs` are the app's names. Pointed outside the home — at `/etc` in the test — the nightly scan had root read and hash that tree, and so did `sudo cipi-scan-manifest <app>`, which the app user may run whenever it likes: `/` would be the whole disk. Both check the physical path first; a release that is not inside the home is not hashed and is reported as a pass that could not complete, with the reason.
- **Smaller ones.** The path of the pre-deploy database snapshot is kept in memory, not in `/tmp/cipi-predeploy-<app>.path` (a name any local user could create first). When Cipi asks an app's own FrankenPHP binary for its PHP version, the binary runs in a session of its own (`setsid`, no terminal): before, it shared the terminal of the admin who ran the command and, where the kernel still allows `TIOCSTI`, could type into it. `_cipi_remount_rw` writes its error to a `mktemp` file.
- **App logs are read as the app user.** `cipi app logs`, `cipi app logs read`, `cipi-read-app-logs` (the panel API's log viewer) and the log excerpt in a failed-deploy email drop to the app user before they open anything under its home; `cipi-read-app-logs` also refuses `..`, a second path and anything that is not a number as page or page size. Same output, same paths for the panel.
- **A new server starts with SSH/SFTP for app users closed from outside.** `setup.sh` writes the `cipi-nossh` rule `cipi ssh apps` already used and sets the default to disabled: a new app gets its SSH password as before, `cipi app create` says access from outside is off, and `cipi ssh apps enable <app>` (or `enable --all`) opens it. Deploys use `ssh localhost` and are not affected. **Servers already installed are not changed**: their default stays what it was.

- **In the panel's trees, Composer, artisan and `.env` edits run as `www-data`.** `/opt/cipi/api` and `/opt/cipi/gui` belong to `www-data`. `cipi api update`, `cipi gui update`, `cipi api status` and the nightly `cipi self-update` ran `composer config`, `composer require`, `composer reinstall` and `composer show` there as root: Composer loads the plugins in `vendor/` and runs the scripts in `composer.json`, both files of `www-data`'s — whoever could run code as the panel's user (a bug in the panel, in one of its dependencies) became root at the next update, which is every night. They now run as `www-data` (`panel_composer` in `lib/common.sh`), with a Composer home of its own in `/var/lib/cipi-panel/composer`. A tree is recognised by where it is, not by who owns it at that moment: `self-update` chowns all of `/opt/cipi` to root before it updates the panel, and what is in the tree is still what `www-data` wrote. The `.env` of both trees — `APP_URL`, `LOG_STACK`, `SESSION_DRIVER`, the SSO keys of `cipi gui sso` — is edited and read as `www-data` too: root's `sed -i`, `>>` and `chown www-data` on that name went wherever a symlink led, and the `chown` handed the file over. The same for `token-abilities.txt`, the SQLite pragmas (root ran `sqlite3` on the path the `.env` names), the copies `cipi api upgrade` / `cipi gui upgrade` take of `.env` and the database before a rebuild (a link there ended up, as a regular file owned by `www-data`, in the new tree), and the permission repair, which chowned and chmodded `storage`, `.env` and `database.sqlite` by name. `cipi gui reset-user` writes the new password in a file of root's making under `/run`, not in `storage/app`. A build directory, which is root's until it is moved into place, is worked on by root as before.
- **logrotate rotates an app's own logs as the app user.** `/etc/logrotate.d/cipi-app-logs` named `/home/*/shared/storage/logs/*.log` and `/home/*/logs/php-fpm-*.log`: root copied, truncated and compressed files by path in directories the app user owns. Each app now has a rule of its own, `/etc/logrotate.d/cipi-home-<app>`, with `su <app> <group>`, and the two `/home/*` lines are gone from the shared rule. No script in the rule — logrotate runs those as root even with `su`. Logs whose group is `www-data` from before the first half of this release are put in the app's own group by the app user: logrotate gives each copy the owner and group of the log, and cannot give a group its user is not in. Written at `cipi app create`, at every deploy and import, removed with the app; the migration does it for every app, shared rule first. A shared rule someone has rearranged is left as it is, and said.
- **One Valkey per app.** Every app got the same `REDIS_PASSWORD`, the server's: any app could read and write the cache, the sessions and the queued jobs of every other app, and one `FLUSHDB` emptied them all. A new Laravel app now gets an instance of its own — `cipi-valkey@<app>.service`, running as the app's user, on its own localhost port (from 6400), with its own password, `/etc/cipi-valkey/<app>.conf` (root:<app> 0640) and `/var/lib/cipi-valkey/<app>` (0700). Instances rather than ACL users on the shared one: an ACL confines an app to a key prefix, and Laravel's prefix is a setting of the app — two apps with the same `APP_NAME` share it. **Apps that exist are not touched**: `cipi valkey isolate <app>` (or `--all`) moves one when you say so — the app goes into maintenance mode, its workers stop, its keys are copied with their expiry (by the prefix the app itself reports, `MIGRATE … COPY`), the `.env` is switched, the config cache rebuilt, workers restarted, maintenance mode off. A copy that is refused leaves the app exactly where it was. An app whose prefix cannot be read is not moved unless you ask for `--no-copy`; one whose `.env` points Redis at another host is left alone. `cipi valkey share <app>` goes back; `cipi valkey flush-shared` empties the shared instance and changes its password once nobody uses it. `cipi app clone` no longer copies `REDIS_HOST`, `REDIS_PORT`, `REDIS_PASSWORD` from the source; `cipi sync` keeps this server's Valkey settings for an app that exists and gives an imported one an instance here (its `.env` arrived with the other server's password, good for nothing). No password is ever on a command line: the client gets it in its environment, the copy on its standard input.
- **The server's SSH keys log in as any app user — and a disabled app accepts nothing else.** `sshd` asks `/usr/local/bin/cipi-ssh-keys` (run as `cipi`) for the keys of the `cipi` user at every login as an app user: no copies to keep in step, and a key removed with `cipi ssh remove` stops working for the apps at once. Those keys already reach root, so this hands out nothing new; what it removes is the reason to enable an app's password just to look at it. An app with SSH access disabled (`cipi ssh apps disable`, the default on a new server) was closed from outside altogether; it now takes the server's keys and nothing else — `AuthenticationMethods publickey`, `AuthorizedKeysFile none` — while an enabled one takes its password and its own keys as before, next to them. Cipi's two older blocks in `sshd_config` become one managed section, validated by `sshd -t` before it replaces the live file; a block someone added lines to is kept. On every server, for every app, by the migration. `cipi ssh apps sync` rewrites the section.
- **`cipi db restore <name> <file>` opens the file as the owner of the tree it is in**: the app user for a dump in an app's home, `www-data` for one in the panel's storage (where the API keeps the dumps uploaded through it). Root opening a name another user controls lends its rights to whatever the name points at — the rule 5.9.0 applied everywhere else under `/home/<app>`. A dump in a directory of root's is read as before.

### Added

- **`cipi autoupdate`** — nginx, MariaDB, PostgreSQL, Valkey, the Node.js runtimes (`/opt/cipi/node` and the system package) and Composer are patched every night at 04:20, with the code of the manual commands: patch releases only, Cipi's configuration kept, `nginx -t` before the reload, a Node runtime checked against its published SHA-256 and SSR apps restarted blue/green only when their runtime changed, Composer rolled back if the new phar does not start. One component after the other, the databases last; a database waits for the next night while a dump or a deploy is running. The four packages stay out of `unattended-upgrades`, which would restart them at any hour. `cipi autoupdate off <name>` for a component you want to patch by hand, `cipi autoupdate run [name]` for now. On for everything unless switched off — on existing servers too, from the migration: **a database patch restarts the database, at 04:20, on the night it arrives.** Composer below 2.10.3 (the security release of 2026-08-27) is updated by the migration itself; `setup.sh` installs nothing older.
- **`cipi pending`** — what is waiting for a person: a reboot installed updates need (Ubuntu's flag, and the newest kernel in `/boot` against the running one), PHP below its security release or end of life, a newer package where the automatic update is off or its last run failed, Composer and Node.js below their security releases, apps that share one Valkey, Ubuntu's security updates switched off, a Cipi logrotate rule that logrotate refuses — and **PHP extensions installed with PECL**. Cipi installs extensions from apt only and has never used PECL; an extension built with `pecl install` is a file no package owns, nothing updates it, and PECL is deprecated by the PHP project in favour of PIE. Checked every morning at 07:30 and mailed when the list changes, then again after a week while it lasts (trigger `pending_report`); `cipi status` shows the list when there is one; `--json` for a script.
- **`cipi reboot`** — whether a reboot is required and since when; `cipi reboot now`; and `cipi reboot auto on [--at=HH:MM]`, off by default: a nightly job that restarts the server only on the nights a reboot is required, after a notification and a two-minute warning, and not while a package installation, a dump, a deploy or another `cipi` command is running.
- **`cipi api token create --full-access`** — a token with the wildcard ability instead of a list: every endpoint and the MCP server, and the abilities later versions of the API add (a token holding today's whole list does not get those). `f` in the checklist. Also `--name=`, `--abilities=a,b` and `--expires=YYYY-MM-DD`, so a token can be created without the prompts — the command the GUI shows when you add a server now works as written.
- **A failed deploy releases its lock.** The Laravel recipes end with `after('deploy:failed', 'deploy:unlock')`, and the migration adds the line to the `deploy.php` of the apps that exist: the deploy after a failed one starts, without `cipi deploy <app> --unlock`. A deploy refused because another one is running is not a failure for Deployer and releases nothing.
- **`cipi auth create <app>` opens the editor** when it is run on a terminal (`--no-edit` to skip): an `auth.json` without credentials is of no use, and getting there took a second command.
- **`cipi deploy <app> --history [--limit=30] [--json]`** — past deploys and rollbacks, newest first: result, release, duration, exit code, trigger, branch, when it started and ended. It reads `deploy.log` and its rotated files, newest first and only as far back as it takes. `--json` gives each run the keys of `last` in `--status --json`, with ISO 8601 times. **`cipi deploy --last [--json]`** is every app's last run in one call (and `cipi deploy <app> --last` one app's). Both also exist with the flag first — `cipi deploy --history <app>` — because a Cipi older than 5.9.0 answers "App '--history' not found" to that form and would *deploy* on the other: the panel uses the safe one. `cipi deploy <app> --releases` finds a release's duration in the rotated logs as well.
- **Horizon is detected at deploy.** When a deploy finds `laravel/horizon` installed, `QUEUE_CONNECTION=redis` in the app's `.env` and no queue worker configured, it enables Horizon (what `cipi worker horizon enable <app>` does) — an app in that state has nothing processing its jobs. In the other two cases it says what to do, once per situation, and changes nothing: with `queue:work` workers already there (they are never replaced on their own) and with another queue connection (the two commands to run are printed; the `.env` is never edited). `cipi worker horizon disable <app>` is remembered: Horizon is not turned back on. Webhook deploys run as the app user and cannot enable it; `cipi pending` lists the apps left without a worker.
- **Databases linked to an app.** `cipi db create --app=<app>` creates a database and shows it as that app's — the WordPress of a custom app, a second database of a Laravel app. `cipi db link <database> <app>` and `cipi db unlink <database>` do the same for one that exists. A link is a line in the app's entry of `apps.json` (`databases: [{name, engine}]`): it is in the projection the panel reads, travels with `cipi sync`, and is gone with the app — the database is not, and `cipi app delete` says which ones it left. It is a label: the database keeps its own user and password. `cipi db list` has an APP column on a terminal, and `--json` carries `app` and `link` for every database — `linked`, `own` (the one created with a Laravel app) or `namespace` (`<app>_…`, what `cipi.yml` lets an app declare). `cipi app show` lists the linked ones.
- **`cipi backup status --json`** — what a backup page is drawn from: the destinations (never their keys), every profile with the apps and databases its globs cover right now, its last run, whether it is overdue or running, and the apps and databases no enabled profile takes. It only reads: no default profile is created and no "overdue" mail is sent, however often it is asked. **`cipi backup list --json [--profile=]`** lists the runs each destination holds with one listing per profile and bucket.
- **`cipi backup run --detach [--profile=NAME]`** starts the run and returns; the output goes to `backup.log`, like the scheduled runs, and `cipi backup status` says how it ended. Under systemd the run gets a transient unit of its own, otherwise a session of its own — the panel's queue worker gives a command ten minutes and takes its children with it when it is recycled.
- **`cipi backup profile edit <name> --exclude-databases=`** (and `--exclude-tables=`) with nothing after the equals sign empties the list; until now an exclusion could be changed but not removed.
- **An optional Git provider step in `setup.sh`.** After the install the wizard asks where the repositories are — GitHub, GitLab (gitlab.com or self-hosted), Bitbucket, Azure DevOps, or Enter to skip — shows where the token is created and which permissions it needs, and saves it with `cipi git <provider>-token` (read without echo). With a token, `cipi app create` adds the deploy key and the webhook to each repository by itself. Skipping changes nothing, and without a terminal the step only prints the command for later.
- **The panel may manage Node runtimes, backup profiles and database links.** `/etc/sudoers.d/cipi-api` gains `cipi node install|default|upgrade|remove`, `cipi db link|unlink`, `cipi backup status --json`, `backup list --json`, `backup run --detach`, `backup verify`, `backup profile add|edit|remove|enable|disable` and `backup destination test`. Migration 5.9.0 rewrites the file on servers with a panel, checks it with `visudo` and puts the previous one back if it is refused. Not there, on purpose: `backup configure` and `backup destination add|edit|remove` (an S3 secret on a command line, which the panel would also keep in its jobs table), `backup key`, `backup fetch`, `backup prune`, and a backup run that is not detached.

### Changed

- `cipi db list`, piped or run by the panel, prints the four columns it always had: the panel API before 1.39 reads that table with a regex.

### Fixed

- **A custom app without a repository can be created from the panel.** `cipi app create --custom` asked "Git — leave empty to use SFTP only" whenever `--repository` was not on the command line — also with no terminal, where the answer is end-of-file: the command stopped there and the panel showed the question as the error (creating a WordPress or any SFTP-only app from the GUI). It now asks on a terminal only. The summary and the prompt also say what a custom app's docroot is: a path inside `~/htdocs`, `/` being `htdocs` itself.
- **`sudo cipi node restart <app>` works.** `cipi-node-switch` accepts a sudo caller only when it is the app itself — right for the rule an app user has, wrong for `cipi`, which is root and merely *started* with sudo by the `cipi` admin or by the panel. `cipi node restart`, `cipi node upgrade --restart`, the process lines of `cipi node status` and the stop in `cipi app delete` were all refused with "cipi cannot manage <app>". `cipi` now calls the switch as root's own action.
- **The daily swap flush cannot take the server down.** Root's crontab ran `swapoff -a && swapon -a` every morning with no check: on a small server whose swap was really in use, everything in it was pushed back into RAM at once and the OOM killer picked what to stop. It now runs only when there is something in swap and the available memory is more than twice that. `setup.sh` for new servers; the migration rewrites that one line of root's crontab and leaves every other line as it is.
- **A failed migration says what state the server is in.** The message read "installation unchanged"; the new release's files were already in place, only `/etc/cipi/version` had not moved. It now says so, that the migration runs again on the next update (the nightly one too), and where the previous files are kept.

- **`cipi scan` notices a hash pass that lost files.** The name of the error file was chosen in a subshell and never reached the caller, so the check for "could not read every file" always found nothing: `cipi scan manifest` installed the short list as the new baseline, and the nightly comparison reported the unread files as removed. The errors are now seen: the manifest is left as it was and the app is reported as not checked, as the code always meant.
- **`cipi app clone` copies a `.env` value with `|`, `&` or `\` in it as it is.** A `|` made sed fail and the clone stopped half way; an `&` came out as the old value pasted into the new one.
- **`cipi sync` updates an app whose `.env` has no `DB_HOST` (or any other `DB_*` key).** The missing key ended the command there without a word — an SQLite app, for one — and the apps after it in the archive were not synced either.
- **`cipi deploy --releases` and the deploy emails show the commit again where a release has its `.git`.** Run by root, git refused a repository owned by another user and the columns stayed empty.

### Tests

- `bash tests/verify-5.9.0.sh`, in two halves. The first: both proofs of concept, the log reader against `..` and a second path, the swap check on sample `/proc/meminfo` values, and the migration run for real against a fake root (every command that would touch the machine stubbed): who leaves `www-data` and who does not, the move of the logs with nginx, supervisor or PHP-FPM refusing the new configuration and everything going back, the stopped worker that stays stopped, the Node switch, one app at a time, a second run that changes nothing. It also runs the new helpers, the `.env` functions with a value that carries a command, the sync `.env` merge, the integrity hashing and the Laravel recipe under `set -e`, on a fake home with `sudo` stubbed. What needs real accounts was run by hand as root against unprivileged users planting symlinks, the previous code and this one side by side on the same fixture, with and without `set -e`: where the previous code changed the owner of the target, overwrote it or printed it, this one leaves it untouched, and on an ordinary home both leave the same files, content, owners and modes (the differences are the ones listed here). `nginx`, `supervisord`, `sshd` and `ssh-keygen` themselves were not run, and none of this ran on a real server: try `cipi deploy`, `cipi app env`, `cipi app edit --php` and a `cipi sync` on a staging server before the release. The older suites that write a vhost or a supervisor program learn the new log directory.
- The second half: the Horizon states and the advice given once; the history across rotated and gzipped logs, a run that starts before a rotation and ends after it, a time `date` cannot read, a control character in a banner, the forms that must never deploy; links (one app at most, own and namespace databases, the four columns checked with the old panel's regex); who opens a dump; the backup JSON (no key in it, covers, overdue, uncovered, nothing written), a detached run really started in its own session; the sudoers rules, parsed by `visudo`.

### Ecosystem

- **cipi/api 1.39.0** — names the full-access role on its side (`cipi:token-create --full-access`, `* (full access)` in the token list); the CLI flag works with older versions of the package too, since the wildcard is Sanctum's own. New with it: deploy history and last deploys, Node runtimes (install, default, upgrade, remove), backup profiles, database links, the upload of a database dump in chunks.
- **cipi/gui 4.2.0** — a security fix of its own (what a user may do on an app is asked of the grants at every request, never taken from the page) and the pages for all of the above: a backup matrix, Node runtimes, the last deploy in the app list, dump upload, a confirmation dialog in place of the browser's, saved Artisan commands, deferred loading everywhere.
- What changes for a server that updates: the server's keys log in as app users; the panel's Composer runs as `www-data`; six components are patched at night (`cipi autoupdate off` to opt out); a mail when something is waiting; a deploy that finds Horizon installed, the queues on Redis and no worker turns Horizon on; where a panel is installed its sudoers file is rewritten. What does not: no app's Valkey, no reboot, no SSH setting of an app.
- Not run for real before the release, and worth a look on a staging server: the per-app logrotate rules (logrotate is not on the machine the release was prepared on — `cipi pending` reports a rule logrotate refuses), the `cipi-valkey@` systemd unit (the instances themselves were run with the unit's command line, as real users, against a real server), the apt side of `cipi autoupdate`, and `systemd-run` for `cipi backup run --detach` (its fallback, a session of its own, was). The sshd section was checked with a real OpenSSH 9.6 on the layouts of existing servers; the panel helpers with the real `www-data` and a real Composer.
- cipi/sdk, cipi-cli, cipi/agent: no change needed. The panels run `cipi` through the same sudoers whitelist, which is written by their own install from now on; `cipi ssh add` from the panel still works. The panel's log viewer asks for the same `~/logs/…` paths and gets the same pages, and cipi/agent reads `~/logs` through the symlinks. A server that had the API or the GUI removed by hand and the sudoers file left behind loses that file with the migration — expected, it reappears with the next `cipi api <domain>` / `cipi gui <domain>`.
- Left as they are, by choice: `open_basedir` keeps `/tmp/` for every app (packages that hard-code it would break with a per-app directory; a sibling app can no longer reach the pool, so it is no longer a cross-app vector), and the nightly self-update follows the `latest` branch without a signature check. On servers installed before this release, password SSH/SFTP for app users stays as it was (`cipi ssh apps disable --all` turns it off for every app user and for apps created later).
- Still as it was: `cipi app create` and `cipi sync import` of a new app write the new home as root (no one can be that user yet); `cipi sync push` passes the passphrase to the remote `cipi sync import` on its command line, visible in `ps` on the target while it runs; `cipi compliance` and `cipi disk` read one line of `REVISION` and of `shared/.env` as root after checking that no link is on the way, and keep only a commit hash or a database name from it.

---

## [5.8.5] — 2026-10-29

From the field: the IP tab of the panel refused every change with `mv: inter-device move failed: '/tmp/tmp.…' to '/etc/cipi/api-ip-whitelist'; unable to remove target: Read-only file system`. Two defects in one line. `cipi api ip-whitelist` built the new list under `/tmp` and moved it into place: when `/tmp` is a filesystem of its own — tmpfs, the default on recent Ubuntu and Debian, or the private `/tmp` of a systemd unit — that move is not a rename but a remove-then-copy, so for a moment there was no whitelist at all (allow all, for the API) and a crash or a full disk in between left none. And the whitelist writer was the one `/etc/cipi` writer without the read-only handling the vault, SMTP and basicauth received in 5.0.x: a root the kernel had remounted read-only after a disk error, or a caller sandboxed by systemd, surfaced as that raw `mv` message, with nothing about the cause.

### Fixed

- **`cipi api ip-whitelist add|remove|set|allow-all` replace the list atomically**: the new content is written to a temporary file next to `/etc/cipi/api-ip-whitelist` and renamed over it. A crash leaves the old list or the new one, never none, and the rename never crosses a filesystem.
- **A read-only `/etc/cipi` is handled like every other mutating write**: the same remount attempt as `vault_write`, then — when it does not help — one error that says which cause it is and what to do, and nothing changed. A root the kernel remounted read-only (`errors=remount-ro`): the mount line, the remount error, `dmesg` and `mount -o remount,rw /`. A process in a mount namespace of its own (a systemd unit with `ProtectSystem=` or `ReadOnlyPaths=`, where `/etc` is read-only for that process alone and looks fine from a shell): the unit that started cipi, read from its cgroup, and the `systemctl show` to run. The panel API answers 422 with the CLI's output, so this is what the IP tab now shows.
- **`cipi api ip-whitelist show` on a read-only `/etc/cipi` no longer aborts**: creating the default file is best-effort and a missing file reads as allow all, as the API middleware already treats it.
- **`cipi api ip-whitelist add|remove|set|allow-all` from the panel no longer wait for the public-IP hint.** The summary printed after every change looks the server's public IP up with a `curl` capped at 5 seconds, a hint for a person at a terminal; the panel API discards that output but waited for it on every click of the IP tab. The hint is computed only when stdout is a terminal.
- **`vault_write` and `vault_seal` write next to the file as well.** Every vault file (`apps.json`, `server.json`, `databases.json`, …) went through the same `mktemp` + `mv`: on a server with a tmpfs `/tmp`, each save of the server's configuration removed the live file and copied the new one in. Now a rename; a failed encryption removes its temporary file and returns an error instead of leaving a half-written one behind.

### Ecosystem

- cipi/api needs no change: the message reaches the IP tab as soon as the server runs 5.8.5 (`cipi self-update`, or the nightly update at 03:50). A server whose root is already read-only cannot self-update until it is remounted: `mount -o remount,rw /` first.
- cipi/gui 4.1.1: every button that calls the server — the IP tab's included — ignores further clicks while the request is out and shows a spinner when the answer takes longer than 150 ms. One Livewire action interceptor for the whole panel; buttons with a `wire:loading` of their own keep it. And a time zone per account (Settings → Profile, UTC until chosen) that every time the panel shows follows.
- Tests: `bash tests/verify-5.8.5.sh`.

## [5.8.4] — 2026-10-29

From the field: a deploy started by a Git push is invisible while it runs — whoever watches the panel sees nothing until the ledger shows the result — and a release that fails its post-deploy healthcheck is a surprise to someone who never meant to set one (the log read `Healthcheck FAILED after 5 attempts — got 404`, on an app whose `/up` route does not exist). Three things change: Cipi can now say whether a deploy is running, whoever started it; the failed check says where it comes from and how to turn it off; and `cipi yml example` no longer arms a healthcheck when committed as it is.

### Added

- **`cipi deploy <app> --status [--json] [--tail=N]`** — is a deploy running right now? Both deploy paths write the same start and end banners to `/home/<app>/logs/deploy.log`, so the answer covers `cipi deploy`, the panel, a Git push through the webhook, cipi/agent and rollbacks alike. `state` is `running` (with `phase` `deploy` while Deployer builds the release, `post-deploy` while the post-deploy steps, cipi.yml and the healthcheck run after it), `queued` (a push the per-minute cron has not picked up yet), `interrupted` (a start banner with no end and nothing alive any more — a reboot or a kill; the lock left behind is what `--unlock` removes) or `idle`. `current` names the trigger, the branch, the previous release, the start time and the seconds elapsed; `last` the result, kind (deploy or rollback), release, duration, exit code and trigger of the last finished run; `--tail=N` adds the last lines of the log. Timestamps carry the server's UTC offset. Read-only and safe to poll: the panel does, every few seconds, to show a deploy it did not start (cipi/gui 4.1.0 through cipi/api 1.37.0, `GET /api/apps/{name}/deploy/status`).
- The start banner of a `cipi deploy` run by the panel API says `trigger=panel` (it said `cli`); the audit ledger already told the two apart. `--status` and the panel now do too, while the deploy runs.

### Fixed

- **A failed post-deploy healthcheck says where the check comes from** — `cipi health set`, the panel's "Enable healthcheck", or a `health:` block in cipi.yml — and how to change it: `--url=`, `--no-postdeploy` to keep the five-minute probe but skip the one after deploys, `cipi health unset` to remove it. A 404 adds the usual cause: Laravel serves `/up` only with the health route on (`bootstrap/app.php`, `health: '/up'`). In the deploy log and in the alert email. Nothing about the check itself changes: it still runs only for an app that has a `health_url`, and it never alters the deploy's exit code.
- **`cipi health set <app> --no-postdeploy`** (or any switch on its own) **keeps the URL and the status already set**; it reset them to `https://<domain>/up` and 200, silently re-aiming a custom URL.
- **`cipi yml example` ships its `health:` block commented out**, as `cipi yml generate` does for an app without one. Committed as it was, with auto-apply on, the example set a healthcheck on `/up` — and the post-deploy verdict that goes with it — on the first deploy. Its header now says what the file is: a catalogue of every section, to prune before committing; applied whole it would also add aliases, redirects, a proxy, databases and backup profiles.

### Ecosystem

- cipi/api 1.37.0: `GET /api/apps/{name}/deploy/status[?tail=N]` (`deploy-manage`), refused with a 503 on a server older than Cipi 5.8.4, and the matching MCP tool. cipi/gui 4.1.0: a deploy in progress — Git push, command line, panel or rollback — is shown on the app page with its live log tail, listed in the Deploy tab, and announced when it ends; every audit row opens its own deploy log; the app page links to its server; the healthcheck card says the check also runs after every deploy.
- Tests: `bash tests/verify-5.8.4.sh`.

## [5.8.3] — 2026-10-28

A security report on the panel API, verified and closed. `GET /api/jobs/{id}` was the one route without an ability: any token of the API, however narrow it had been scoped with `cipi api token create --abilities=…`, could read the result and the CLI output of any job by its id. The output of an app create holds the SSH and database passwords, that of a database create or password change the database password. The id is a UUID that only the caller of the job receives, so it had to leak first (a CI log, a shared screen); still, a scoped token must not read what it could not do.

### Security

- **cipi/api 1.36.1 — a job is shown only to a token holding the ability the job was created under**: `apps-create` for `app-create`, `dbs-manage` for `db-password`, `deploy-manage` for a deploy, `apps-artisan` for `app-artisan`, one ability per job type, the same one the route that queued it enforces. Any other token gets the `404 Job not found` of an unknown id, so an id alone tells nothing. Every token that could start a job can still poll it: the GUI's token has every ability, a CI token reads the deploy it started. MCP is unchanged (`mcp-access` is the one ability of every MCP tool). Installed servers get it with the nightly `cipi self-update`, which updates cipi/api from Packagist in the same run, or now with `cipi api update`.
- **Jobs that hold a password are kept one day, not fourteen.** The daily maintenance of the panel API (`cipi-api-maintain`, 04:15) already pruned finished jobs after 14 days; `app-create`, `db-create` and `db-password` jobs are now pruned after 24 hours. The panel, cipi-cli and the SDK read the result as the job completes; nothing reads it later. Migration 5.8.3 rewrites the maintenance script on servers with the API installed and runs it once.

### Ecosystem

- cipi/sdk, cipi-cli and cipi/agent need no code change: `wait()`, `jobs show|wait` and `panel_job` run with the token that queued the job. Their docs now say which ability a job read needs. The GUI's token holds every ability and is not affected.

## [5.8.2] — 2026-10-28

From the field again: a new server, and the end of the install lost the one line that mattered. The credentials were followed by a page of optional commands, the "save these" warning scrolled past, and a fresh server whose root password nobody wrote down is a server to reinstall. Three things change: the installer, the two panel commands, and a way to get the passwords back — with two fixes that were waiting in the same tree, the GUI that never updated and a `cipi yml plan` that never settled.

### Changed — the installer: keys, a plan, the credentials, then the rest

- **More than one SSH key.** After the first key the installer asks `Add another SSH public key? [y/N]` until Enter; each key is checked and shown with its type, fingerprint and comment, a duplicate is refused. `SSH_PUBKEY` (non-interactive) may hold several keys, one per line. Without a terminal and without `SSH_PUBKEY` it stops with the command to use, instead of looping on an empty read.
- **A plan before anything is installed**: the server (IP, hostname, OS), the SSH access it will set up (the keys, root without SSH login, passwords off), the stack, which passwords will be generated, and `Proceed with the installation? [Y/n]`. `n` leaves the machine untouched.
- **The credentials in one layout** at the end: a title, then `User:` and `Password:` under it, the same rows for every block — Root, MariaDB, Valkey, and PostgreSQL, Meilisearch, the backup key when they exist — so one block is one password-manager entry. The warning comes first, and the installer **waits until `y` to "Have you saved these credentials?"** before it prints anything else.
- **The optional layers are questions**, after that confirmation: `Install the panel API now?`, then `Install the web GUI on this server now?`. Each asks its domain and runs the normal command (stdin on the terminal: the script's own stdin is the pipe from wget), and offers another go when it fails. What was a page of five numbered steps is four lines of commands for later.

### Changed — `cipi api <domain>` and `cipi gui <domain>` finish the job

- **DNS check first.** Both resolve the domain before touching anything: it must point at this server — its public address or one of the machine's own; the Cloudflare proxy ranges count, HTTP-01 is answered through the proxy. A name that does not resolve, or points elsewhere, stops the command with the record to create and nothing installed: `DNS: api.example.com points to 1.2.3.4, this server is 5.6.7.8`. `--skip-dns-check` for a NAT or a proxy Cipi cannot see through. `cipi api ssl`, `cipi gui ssl`, `cipi api move` and `cipi gui move` run the same check (`move --no-ssl` does not: a move staged on purpose).
- **The certificate is part of the setup.** `cipi api <domain>` and `cipi gui <domain>` end with the Let's Encrypt certificate, and their summary shows `https://`. When certbot fails anyway (port 80 closed, a rate limit) the summary says so, names `cipi api ssl` / `cipi gui ssl`, and the command exits 1. `--no-ssl` skips it on purpose.
- **A token offered at the end of `cipi api`.** On a terminal, after the summary: `Create an API token now? [Y/n]` runs the token wizard, so a first install ends with what the GUI panel, cipi-cli and CI need. A script (no terminal) and `--no-token` get the command instead.
- `cipi gui` ends with the next step: Connections → Add this server with its API URL and a token when the API is on the same server, `cipi api <domain>` on each server to manage otherwise.
- Help, shell completion (`--no-ssl --no-token --skip-dns-check` after the domain, `--skip-dns-check` after `ssl`), README and docs follow.

### Added — `cipi credentials`: the install summary again, and exported

- `cipi credentials` prints the same card as the installer from the encrypted `/etc/cipi`: root, MariaDB root, PostgreSQL, Valkey, the Meilisearch master key and the backup encryption key, each when it exists. Logged in as `cipi`: `sudo cipi credentials`.
- `cipi credentials export [--output=FILE]` writes them as plain CSV, `title,url,username,password,notes`: the layout 1Password, Bitwarden, Apple Passwords, Chrome, KeePassXC, Proton Pass and the rest import (one entry per row, a confirmation of the column mapping at most). Stdout by default, so nothing is left on the server: from your own machine, `ssh cipi@<ip> sudo cipi credentials export > cipi.csv`. `--output` writes mode 600 and refuses to overwrite an existing file.
- Every show or export is logged (`cipi.log`) and raises the notification trigger `credentials_show` (Security), on by default like `su` and `sudo`.
- `cipi help credentials`, shell completion; `cipi help reset` points to it.

### Added — `cipi gui sso`: single sign-on for the panel (issue #515)

- `cipi gui sso set --issuer=<url> --client-id=<id> --client-secret=<secret> [--label=<text>] [--domains=<a.com,b.com>] [--only] [--scopes=<list>]` turns on OpenID Connect sign-in in the panel: Microsoft Entra ID (`https://login.microsoftonline.com/<tenant>/v2.0`), Google Workspace, Okta, Keycloak, Authentik — anything with a discovery document. It writes the settings to the panel's `.env` (Cipi's file to write), clears the config cache and prints the **Redirect URI** to register at the identity provider (`https://<panel>/auth/sso/callback`). The secret is asked on the terminal when the flag is omitted.
- Who gets in: people who already have an account (seeded, invited) are matched by email and linked to their identity on first sign-in; with `--domains`, a first sign-in from one of those email domains creates an account with role `user` and no access, to be granted in Team. Anyone else is refused. The identity provider is the authority for MFA: the panel's TOTP step is skipped after an SSO sign-in.
- `set` with a new issuer or client id forgets the identities linked so far (an identity's `sub` is per provider, and Entra ID's is per app registration): everyone links again at the next sign-in. Entra ID wants the tenant-specific issuer, `https://login.microsoftonline.com/<tenant-id>/v2.0`, not `common`.
- `cipi gui sso only on` switches password sign-in off for everyone; `cipi gui sso only off` and `cipi gui sso disable` are the break-glass, from the server, so a misconfigured provider never locks the panel. `cipi gui sso status` shows it all with the secret masked. Logged, notification trigger `gui_sso` (Security).
- Needs cipi/gui 4.0.2 (`cipi gui update`); the command warns when the panel is older.

### Fixed — the GUI never updated: every panel stayed on the version of its last `composer.json`

`cipi gui update`, and the nightly `cipi self-update` that calls the same step, download the current cipi/gui into `/opt/cipi/cipi-gui` and run `composer require cipi/gui:@dev` on a path repository copied into `vendor/` (no symlink, because of PHP-FPM's `open_basedir`). Composer identifies a path repository by the sha1 of its `composer.json`, not by its files: with an unchanged `composer.json` (cipi/gui's last changed at 3.0.0) it reports nothing to change and leaves `vendor/cipi/gui` as it was. The synced package moved on every night, the panel did not.

- The update step now runs `composer reinstall cipi/gui` after the require (`composer update cipi/gui` when reinstall is not available), then compares the version in `vendor/cipi/gui` with the synced package and fails loudly when they differ: `vendor/cipi/gui is 3.3.0, the synced package is 4.0.0 — the panel did not update (run: cipi gui update)`. The success line names the version installed. Migrations, config publish and the theme refresh run as before.
- Nothing to do on installed servers: the next `cipi self-update` (03:50 nightly) runs the fixed step and brings every panel to the current cipi/gui.

### Fixed — `cipi yml plan` never reached "in sync" (the panel kept saying "N changes to apply")

Some comparisons of the plan could not converge after an apply, so the cipi.yml tab counted them as pending forever.

- `update backup profile <name>` was emitted for every declared profile that existed, with no comparison at all. The plan now builds the profile the file asks for (the same code apply saves, `_yml_backup_profile_desired`) and lists it only when the stored one differs.
- `update queue worker <queue>` was emitted for every declared queue whose Supervisor program existed. The plan now reads processes, tries and timeout back from the program (as `cipi yml generate` already did) and lists only a worker that differs.
- `healthcheck …`: a `grace` set earlier (`cipi health set --grace`, an older file) was never cleared when the file omits it; apply now unsets it.
- `php.ini <key> = 1 (was On)`: the plan compared the raw value with the one `cipi ini` stores (On/Off for flags). It now compares the normalised value, and a value `cipi ini` would refuse blocks the plan with its name instead of ending the apply halfway (`_ini_set` exits; it runs in a subshell now, so a refused key fails its own action only). `opcache.jit: off` as a YAML boolean arrived as `Off` and was refused: the spelling is normalised.
- `enable search`: an app Meilisearch knew but `apps.json` had lost (restored or rewritten) was "applied" every time without `search: true` coming back; it does now.
- `scheduled commands — N managed cron entries` came back once more after an apply that also changed the PHP version: the lines are now built at apply time with the version in force. `cipi schedule on|off` (and the `schedule:` action) dropped the `# cipi-yml` lines from the crontab; they are kept. A managed cron running `artisan schedule:run` no longer counts as the Laravel scheduler, which made `schedule: false` and `crons` undo each other on every apply.

No migration: nothing to do on installed servers beyond the nightly `cipi self-update`.

### Ecosystem

- cipi/gui 4.0.2: **single sign-on over OpenID Connect** (the `cipi gui sso` settings above: a "Sign in with …" button, PKCE, identity from the provider's userinfo endpoint, accounts matched by email, optional auto-created accounts per domain, SSO-only mode, a read-only card in Settings → Panel). From the same field report as this release: the header's server switcher and the per-server sidebar entries follow the Connections page without a reload (a server added, renamed, removed, enabled or disabled, a test that changed its state), the header follows Settings → Profile, a job closed with "Run in background" keeps being polled and reloads what it changed when it finishes, a failed job reloads the Apps, Databases and Server pages, App → Deploy re-reads its ledger after a deploy started elsewhere on the page, and App → Logs refreshes after a job of the app. `cipi gui update` (or the nightly self-update) brings it in.

---

## [5.8.1] — 2026-10-27

### Fixed — `cipi deploy` exited 1 after a successful deploy (the panel and the API showed it as *Failed*)

Since 5.2.3 the success branch of `cipi deploy` ended on `[[ $post_rc -ne 0 ]] && return "$post_rc"`. With the post-deploy steps fine — or none declared — the test is false, the line's status is 1, and under `set -e` that 1 became the exit code of a command that had just printed `✓ Deploy completed`. In a shell `$?` was 1; cipi/api marks a job by the exit code, so every deploy started from the GUI, the API, the CLI client or an MCP tool ended as **Failed**, with the success line quoted as the error and the Git-key hints under it. The release was live each time and nothing was rolled back. Webhook deploys take another path (`cipi-app-deploy`) and were not affected.

- The branch returns the post-deploy status itself: 0 when the steps passed, the step's code when one failed with `post_on_failure: abort`, 1 with `warn`.
- `cipi deploy` prints the post-deploy steps as they run and ends them with `✓ Post-deploy: <summary>` (`[ERROR] Post-deploy: …` when one failed). The heading, the per-step lines and the verdict were captured into the summary before, so they reached the notification mail and never the terminal or the panel's job output; the mail keeps the one-line summary. `cipi yml post-deploy <app>` shows its steps the same way.
- No migration.

### Ecosystem

- cipi/gui 4.0.1 tells a deploy that published and then failed from a failed one, and names this bug for servers before 5.8.1.

---

## [5.8.0] — 2026-10-27

A request from the field: one repository deployed as a staging app and as a production app, and one `cipi.yml` that could not serve both — its databases must be named after the app, its healthcheck must sit on the app's domain, its aliases differ. The file now follows the app's environment, and it can say which branch to deploy.

### Added — `cipi app create --env`: an environment label per app

- `cipi app create --env=staging` (default `production`; lowercase letters, digits, `-` and `_`, max 32 chars). The wizard asks it after the branch, with the default on Enter. `cipi app edit <app> --env=…` changes it, `cipi app clone <src> --env=staging` names the copy (without the flag the clone keeps the source's label), `cipi app show` prints it, and `apps-public.json` carries `env` for the API, the GUI and the CLI — `production` when an app predates 5.8.0 and has no key.
- The label is written to the app's `shared/.env`: `APP_ENV=<env>` (Laravel's own switch, hard-wired to `production` until now) and `CIPI_ENV=<env>` (Laravel and Node apps). `cipi app edit --env` updates both, `cipi app clone` no longer copies the source's `APP_ENV` over the clone's, and `cipi sync import|update` keeps them in step. Migration 5.8.0 adds `CIPI_ENV` to existing apps that lack it and leaves `APP_ENV` alone.

### Added — `cipi-<env>.yml`: a cipi.yml per environment

- An app with label `<env>` reads `cipi-<env>.yml` (or `.yaml`) before `cipi.yml`, in each place it already looked: the live release, a custom app's `htdocs/`, then `shared/`. A production app reads `cipi-production.yml` then `cipi.yml`, so a repository with the plain file alone behaves as before. One repository can now carry `cipi-staging.yml` next to `cipi.yml` and each app finds its own.
- The server picks the file from the app's label; the file never says which app it is for. A `cipi-<env>.yml` that fails validation is an error naming the file, never a silent fall back on `cipi.yml` — a staging app must not apply production's configuration because of a typo. The post-deploy runner, which runs as the app user and cannot read `apps.json`, takes the label from `CIPI_ENV` in `.env`; `cipi deploy` and the webhook therefore read the same file.
- `cipi yml auto <app> status` prints the environment and the file in use; `cipi yml plan --json` and `cipi yml auto --json` carry `env`. `cipi yml generate` names the file to commit (`cipi-staging.yml` for a staging app; `--save` writes it under that name) and the "No cipi.yml found" message lists the names it looked for.
- nginx denies `/cipi-<anything>.yml|yaml` as it denied `/cipi.yml` (lib/app.sh `_nginx_cipi_yml_deny_block`). Migration 5.8.0 widens the rule on every vhost written before it, keeps the previous vhosts in `/var/lib/cipi/vhost-backup-5.8.0` and puts them back if `nginx -t` refuses.

### Added — `deploy.branch` in cipi.yml

- `deploy: { branch: develop }` declares the git branch the app deploys, with the validation of `cipi app edit --branch` (letters, digits, `.`, `_`, `/` and `-`, max 191 chars, never `..`). `cipi yml plan` shows `deploy branch: main → develop (from the next deploy)`; `cipi yml apply` goes through the same code as `cipi app edit --branch` (`app_branch_set`: `apps.json`, the Deployer recipe, `CIPI_DEPLOY_BRANCH` in `.env` or the Node webhook config), so the two paths cannot drift. Blocked for an app without a repository. `cipi yml generate` emits it, `cipi yml example` documents it.
- The usual pair: `cipi-staging.yml` with `branch: develop`, `cipi.yml` with `branch: main`.

### Ecosystem

- cipi/api, cipi-cli, the PHP SDK, the GUI, cipi/agent and Cipi Studio take and show `env` on app create, edit and show, and `env` on the cipi.yml endpoint, in their own releases.

---

## [5.7.2] — 2026-10-27

Six reports from one user in the field, and the PHP advisory of 2026-10-21 taken one step further.

### Fixed — `deploy.post` steps never ran on webhook deploys (`post-deploy summary:  (exit=127)`)

`cipi-app-post-deploy` runs as the app user and sources `/opt/cipi/lib/yml.sh` for the `deploy.post` steps of `cipi.yml`. `setup.sh` and `cipi self-update` installed every lib `0700 root`, so the source failed, the runner's function did not exist, and each webhook deploy logged `post-deploy summary:  (exit=127)` followed by `post-deploy steps failed — see above` — with no step declared at all. `cipi deploy` from a shell or the panel runs as root and never showed it.

- `yml.sh` is installed `0644` (the lib directories `0755`); migration 5.7.2 fixes servers already installed.
- The runner now checks that it can read and load the lib before it starts, and says what is wrong in the deploy log (`post-deploy runner: cannot read … (mode 700)`), with exit 2 kept apart from a failed step.
- `cipi-app-deploy` reads the post-deploy summary from the lines of this run only: the log is cumulative, and an older deploy's summary could stand in for a missing one.

### Fixed — a refused GitHub deploy key said `HTTP 404: Not Found` and rotated the key

GitHub answers 404, not 403, to a token that may not see or administer a repository. `cipi git refresh` took every refusal for "this key is already used on another repository", generated a new key, failed again with the same 404 and left the app with a key no repository knew. `cipi app create` swallowed the forge's answer altogether (`Could not add deploy key — add it manually`), and the panel showed nothing.

- Every forge call that fails says what the code means and what to do: a GitHub 404 names the repository and the token permissions it needs (fine-grained: *Administration: Read and write* for deploy keys, *Webhooks: Read and write*; classic: `repo` and `admin:repo_hook`); 401 is a revoked token; the same for GitLab (`api` scope, Maintainer) and Bitbucket (*Repositories: Admin*).
- `cipi git refresh` rotates the key only when the token can see the repository; otherwise it stops and says so.
- The `cipi app create` summary carries the forge's answer, and when the deploy key is in but the webhook is not it says that a push will not deploy until `cipi git refresh <app>` (or the hand-added webhook) exists. A forge without HTTP webhooks (Origin, CodeCommit) is told apart from a refused one.

### Fixed — `cipi www force-from-root|force-to-root` refused an app on a wildcard domain

An app whose primary domain is `*.example.com` was refused (`there is no www/apex pair to redirect`), which left a multi-tenant app with no way to send `example.com` to `www.example.com`. The pair of a wildcard primary is the one of its base: the wildcard serves `www.example.com` in nginx, the apex joins as an alias, and the dedicated server block of the redirect host wins over the wildcard. `cipi.yml` (`app.www`) and `cipi yml generate` follow. When the redirect added the pair alias, the certificate hint is printed, as `cipi alias add` does.

### Added — `cipi use <app>`: a default app for the per-app commands

`cipi use shop` makes `shop` the app `cipi deploy`, `cipi app logs|env|artisan|edit`, `cipi yml plan|apply`, `cipi worker list`, `cipi ssl install`, `cipi www …`, `cipi alias …`, `cipi health …` and the other per-app commands act on when no app is given; they print `→ shop (default app — cipi use)` on stderr. `cipi use` shows it, `cipi use --clear` removes it; `CIPI_APP=<app>` does the same for one shell and wins over the file. It is filled in only where the app is a required argument today, so nothing that works changes meaning: `cipi git refresh|check` and `cipi scan` without an app still mean every app, and `cipi app delete|reset-password|reset-db-password|convert|clone` and `cipi db …` still want the name. The panel API runs as `www-data` and never gets a default. Tab-completion and `cipi help use` know it.

### Added — `CIPI_DEPLOY_BRANCH` and `REDIS_*` in a new Laravel app's `.env`

- `CIPI_DEPLOY_BRANCH=<branch>` is written at `cipi app create` and kept in step by `cipi app edit --branch` and `cipi sync import`: the webhook of cipi/agent deploys a push to that branch and answers "skipped" to every other one (before, every push deployed). Migration 5.7.2 adds the key to existing Laravel apps that lack it; a value already there is left alone.
- `REDIS_HOST`, `REDIS_PASSWORD` and `REDIS_PORT` point at the local Valkey with the password Cipi set at install. Cache, session and queue stay on the database; switching one is now a one-line change instead of a hunt for the password. `cipi reset valkey-password` updates `REDIS_PASSWORD` in every app `.env` that still holds the previous password and names the apps it touched; a value set by hand is left alone.

### Added — `cipi backup profile remove <name> --purge`

Removing a profile kept its archives until a remaining profile's age-based retention took them, and with none they stayed for good. `--purge` deletes every run of the profile now, on every destination; on a terminal the question is asked after the removal is confirmed. `--purge` also works for a profile that is already gone, to clear what it left behind. Without it the message says how many runs stay and how to delete them.

### Added — `cipi deploy <app> --releases` shows how long each deploy took

A `TOOK` column, read from the end banner of the deploy log (`duration=54s`), next to the date and the commit of each release.

### Security — PHP advisory mitigations in `fpm/conf.d/99-cipi.ini` and the Node webhook pool

- `session.upload_progress.enabled = 0` and `fatal_error_backtraces = 0` (the 2026-10-21 advisory, CVE-2026-109618/109619) are written to each PHP version's `/etc/php/X.Y/fpm/conf.d/99-cipi.ini` by `cipi php install`, `setup.sh` and migration 5.7.2, so the stock `www` pool and any pool written by hand carry them too. Every Cipi pool had them as `php_admin_flag` since 5.6.3; the Octane ini is unchanged and now shares the generator.
- The Node webhook pool sets `file_uploads = off`: the receiver reads a JSON body and nothing else, so the multipart request path of CVE-2026-109618 is closed there.
- `cipi ini keys` lists the two hardening keys under *Not settable here* with the reason, instead of "Unknown or non-settable key".

### Migration

`lib/migrations/5.7.2.sh`: makes `yml.sh` readable by app users; appends the missing hardening lines to each installed version's `fpm/conf.d/99-cipi.ini` (matched by key, a hand-set value is kept); renders the Node webhook pools again with a backup in `/var/lib/cipi/fpm-pool-backup-5.7.2/` and a rollback on a refused `php-fpm -t`; adds `CIPI_DEPLOY_BRANCH` where it is missing; restarts the PHP-FPM versions whose ini or pools changed. `tests/verify-5.7.2.sh` runs the migration with stubs, the post-deploy runner against an unreadable and a readable lib, and the new helpers.

---

## [5.7.1] — 2026-10-23

### Security — PHP hardening for Octane apps (CVE-2026-115560)

On 2026-10-23 the PHP project disclosed CVE-2026-115560, a remote code execution in session handling with no fixed release yet. Its mitigation is the one the 2026-10-21 advisory already gave for CVE-2026-109619: `session.upload_progress.enabled=0`. Since 5.6.3 every PHP-FPM pool Cipi writes carries it, so PHP-FPM apps, Node webhooks and the panel API and GUI need nothing new. Octane apps did not have it: FrankenPHP runs the PHP inside its own binary and never reads an FPM pool.

- **Every Octane app now loads `/etc/php/cipi-octane.d/99-cipi-hardening.ini`** with `session.upload_progress.enabled = 0` and `fatal_error_backtraces = 0`, the same settings as `fpm_pool_hardening`. The `<app>-octane` Supervisor program sets `PHP_INI_SCAN_DIR=":/etc/php/cipi-octane.d"`. The leading `:` keeps the compiled-in scan directory, so the `php` that starts Octane still loads its `conf.d`, and Octane passes the variable on to the FrankenPHP binary. The settings load at startup, so `ini_set()` cannot turn upload progress back on. `fatal_error_backtraces` exists only from PHP 8.5; earlier PHP ignores the key.
- The exploit needs an app that sets `session.serialize_handler` to `php_binary` or `php_serialize` and switches it to `php` with `ini_set()` before `session_start()`. Laravel does not use PHP's native sessions, so Laravel apps on Octane were not exposed to this CVE. The setting still closes the upload-progress path of CVE-2026-109619 on a FrankenPHP binary that is not yet on a patched PHP.

### Migration

`lib/migrations/5.7.1.sh`, on servers with Octane apps:

1. Writes `/etc/php/cipi-octane.d/99-cipi-hardening.ini`.
2. Renders each Octane app's Supervisor program again. The previous file is kept in `/var/lib/cipi/supervisor-backup-5.7.1/` and put back if `supervisorctl reread` refuses the new one.
3. Restarts each rewritten Octane program, since the settings load at startup. Expect a few seconds without answers on those apps. A program that was stopped stays stopped.

---

## [5.7.0] — 2026-10-23

### Added — move the panel API and GUI to another domain, remove the API

The API and the GUI each run on a domain of their own, with their own Nginx vhost and certificate. Until now, changing that domain meant running `cipi api <domain>` again. That rewrote the vhost without the lines certbot had added, so the API went back to plain HTTP. The certificate for the old domain stayed on the server and certbot kept trying to renew it.

- **`cipi api move <domain>`** moves the API, MCP server and Swagger docs to a new domain. It keeps the same Laravel app, tokens, job history and IP whitelist. It rewrites the vhost, updates `api.json` and `APP_URL`, restarts the queue worker, deletes the old domain's certificate (including any `-0001` copies), then issues one for the new domain. `--no-ssl` skips the new certificate. If certbot fails, the move still completes and the output says what to fix before running `cipi api ssl`. If the new vhost fails `nginx -t`, the old vhost goes back and nothing else changes. Every client of the server needs the new URL: GUI connections, cipi-cli, the PHP SDK and MCP clients.
- **`cipi gui move <domain>`** does the same for the control panel. Admins, 2FA and saved connections stay; admins sign in again, since sessions belong to the old domain. A GUI routed through Cloudflare Zero Trust is refused until `cipi zt hostname remove --gui`, because the tunnel route, DNS record and Access app belong to the old hostname. Afterwards run `cipi zt hostname add --gui`.
- **`cipi api remove [--force]`** (alias `uninstall`) removes everything `cipi api <domain>` set up:
  - the `cipi-queue` service
  - the Nginx vhost and PHP-FPM pool
  - the scheduler, maintenance and nightly update crons and their logrotate files
  - the certificate
  - `/opt/cipi/api`, `/opt/cipi/api.old` and the upgrade backups, which hold the panel `.env` and the token database
  - `api.json`, the IP whitelist and the API logs

  Apps, databases and the GUI are not touched. `/etc/sudoers.d/cipi-api` stays: every Cipi install has it, and migrations keep it current.
- **`cipi gui remove`** also refuses a GUI that is still on the tunnel, and keeps a certificate that an app still uses.

### Changed — a panel's domain is its own

Customers put the API or the GUI on the domain of an app. Nginx then has two vhosts with the same `server_name`, serves only one of them, and the certificates overwrite each other's lines. Cipi now refuses that in both directions:

- `cipi api <domain>`, `cipi gui <domain>` and both `move` commands refuse a domain or alias that belongs to an app, and refuse the other panel's domain. The error suggests a subdomain, for example `api.example.com`.
- `cipi app create`, `cipi app edit --domain`, `cipi alias add`, `cipi app clone`, `cipi sync import` and cipi.yml aliases refuse the API or GUI domain.
- `cipi api <domain>` and `cipi gui <domain>` on a panel that is already configured at another domain stop, and point to `move` (or to `remove` and a fresh setup). This replaces the silent change of domain.
- `cipi api status` and `cipi gui status` warn when an existing panel shares its domain with an app or with the other panel, and suggest `move`.

### Fixed

- **`cipi gui ssl` reported success when certbot failed.** It now exits 1 with the same message as `cipi api ssl`, and names the certificate after the domain (`--cert-name`). The interactive certbot fallback is only offered when a terminal is attached.
- **`cipi gui remove` deleted the certificate of its domain even when an app used the same domain.** It now keeps it, and says so.

No migration: nothing on installed servers changes until one of these commands runs.

---

## [5.6.4] — 2026-10-22

### Fixed — `cipi yml auto <app> on` did nothing on Git-webhook deploys

A push deployed the code and never applied cipi.yml, even with auto-apply on. The webhook path runs as the app user (`cipi-app-deploy`, from the app's crontab), and it decided whether to apply by checking `test -f /etc/sudoers.d/cipi-<app>-yml`. On Debian and Ubuntu `/etc/sudoers.d` is `0750 root:root`, so the app user cannot see into it: the test was always false and the step was skipped without a word in the deploy log. `cipi deploy` (from a shell or the panel) runs as root and was not affected.

- **The wrapper asks sudo instead** (`sudo -n -l` for the exact command line the rule allows, the way the Node recipe already checks for `cipi yml node-sync`), and runs the apply with `sudo -n`, so a missing rule can never wait for a password.
- **`cipi app delete` removes `/etc/sudoers.d/cipi-<app>-yml` too.** It was left behind, and a new app created later with the same name inherited the rule.
- **`cipi sync import` and `cipi sync update` write the rule** when the imported app has auto-apply on. `apps.json` carried `yml_auto` across, `/etc/sudoers.d` did not, so the imported app applied cipi.yml on `cipi deploy` and skipped it on a push.
- **`cipi yml auto <app> status` says when the rule is missing** while auto-apply is on. `cipi yml auto <app> on` writes it again.

### Added — cipi.yml for the panel API and its clients

- **`cipi yml plan <app> --json`** prints the whole picture as one object: `file` (null when the release has none), `auto`, `valid` with `errors` and `warnings`, `changes` (`kind`, `summary`), `blockers`, `notes`, `in_sync`. A missing, invalid or blocked file is still a plan and exits 0; only an unknown app is an error.
- **`cipi yml auto <app> status --json`** prints `{app, auto, sudoers, file}`. `cipi yml auto <app> --json` is the same.
- **The panel API may run `cipi yml plan *`, `cipi yml apply *` and `cipi yml auto *`** ([cipi/api](https://github.com/cipi-sh/api) 1.35.0: `GET /api/apps/{name}/yml`, `POST …/yml/apply`, `POST …/yml/auto/enable|disable`, abilities `yml-view` and `yml-manage`). The GUI, `cipi-cli yml`, the PHP SDK and Cipi Studio use them. The sudoers wildcard cannot keep `--file=` out, and a parser pointed at another file would quote its lines back in the errors, so **`--file` is refused when the caller is www-data**.

### Migration

`lib/migrations/5.6.4.sh`:

1. Installs the fixed `/usr/local/bin/cipi-app-deploy`.
2. Rewrites `/etc/sudoers.d/cipi-api` with the three `yml` entries.
3. Brings every app's `/etc/sudoers.d/cipi-<app>-yml` in line with `yml_auto` in `apps.json`: written where auto-apply is on, removed where it is off.
4. Removes the rules of apps that no longer exist.

Steps 3 and 4 run only when `apps.json` could be read, so an unreadable vault never looks like a server without apps.

---

## [5.6.3] — 2026-10-21

### Security — PHP security release of 2026-10-21 (CVE-2026-109618, CVE-2026-109619)

PHP 8.5.12, 8.4.27, 8.3.36 and 8.2.35 fix two unauthenticated remote code execution bugs (CVSS v4.0 9.2) in every SAPI that serves web requests: PHP-FPM, mod_php, php-cgi, FrankenPHP and LiteSpeed. One corrupts request data when PHP runs out of memory (CVE-2026-109618). In the other, request state survives after its memory is freed and the next request on the same worker uses it (CVE-2026-109619). The PHP project says only the update is a complete fix. This release brings it in and narrows the attack paths until it is in.

- **The patch goes in on self-update.** The migration runs `cipi php upgrade` straight away. If the repository already has the patched packages, they are installed and every PHP-FPM service is restarted: a stale worker is exactly what CVE-2026-109619 exploits, so a restart is required, not a reload.
- **PHP packages come from packages.sury.org first.** Same maintainer and packages as the Launchpad `ppa:ondrej/php`, but sury.org publishes first: on release day it had the fixed builds for Ubuntu 24.04 while the PPA was still building them. New installs and `cipi php install` now pick sury.org → PPA → Ubuntu archive (it was PPA → sury.org → archive). The migration moves existing servers off the PPA when sury.org has their suite. The PPA is removed only after the sury.org keyring and source are in place, so a failed download leaves the server as it was. Packages already installed from the PPA stay until a newer version replaces them.
- **`cipi php upgrade` runs every night**, not every Sunday. The weekly schedule could leave a server six days behind a release like this one. With nothing to upgrade, a run costs one `apt-get update` and restarts nothing. A schedule changed by hand is left as it is.
- **`cipi php upgrade` reports the patch level** of each installed version against the oldest patched release: *patched*, *VULNERABLE* (the fix exists but this server does not have it, typically because the repository has not published it yet), *distro* (a build from the Ubuntu archive, which backports fixes without changing the version number, so check `apt changelog php8.3-fpm`), or *END OF LIFE*. A vulnerable version makes the run exit 1, so the nightly cron mails a failure until the fix is in. `cipi php list` shows the same status, and `--json` adds `patch`, `security` and `security_floor`.
- **Octane apps are checked too.** FrankenPHP runs on the PHP built into the binary that Octane downloads into the release, and apt never updates that binary. `cipi php upgrade` runs `current/frankenphp -v` as the app user and flags any build on PHP older than the fixed release. To fix one, run `php artisan octane:install --server=frankenphp` as the app user in `current/`, then `supervisorctl restart <app>-octane`.
- **Every FPM pool Cipi writes turns off the two confirmed paths** of CVE-2026-109619: `php_admin_flag[session.upload_progress.enabled] = off`, and `php_admin_flag[fatal_error_backtraces] = off` on PHP 8.5 (the setting does not exist earlier). This covers app pools, Node webhook pools and the panel API and GUI pools. They are set as `php_admin_flag` so that they apply before the request is parsed, and `.user.ini` or `ini_set()` cannot turn them back on.

PHP 8.1 and older no longer get fixes from the PHP project: `cipi php list` marks them END OF LIFE. Cipi installs 8.3 and later only, so this affects servers set up before 4.5.4. PHP 8.2 gets its last fixes on 31 December 2026, and the report says so.

Not changed on purpose: the advisory also suggests `memory_limit=-1` and a lower `post_max_size` for servers that cannot update. Neither is a default, since an unlimited memory limit trades this bug for runaway workers and a 32M body limit would break uploads that work today. Both stay available through `cipi ini set`, server-wide or per app (`--app=`): `upload_max_filesize=30M` and then `post_max_size=32M`, or `memory_limit=-1` together with a memory cap on the `phpX.Y-fpm` service (systemd `MemoryMax=`). Do not use `RLIMIT_AS` or `RLIMIT_DATA` for this: the advisory warns that they can trigger the allocation failure behind the bug.

### Migration

`lib/migrations/5.6.3.sh`:

1. Renders the app and Node webhook pools again and adds the two lines to the `cipi-api` and `cipi-gui` pools. Their generators would also empty the panel logs, so those two pools are edited in place. The previous pools are kept in `/var/lib/cipi/fpm-pool-backup-5.6.3/`, and a version whose new pools fail `php-fpm -t` gets the old ones back.
2. Moves the `cipi php upgrade` cron from weekly to daily.
3. Moves the PHP package source from the ondrej PPA to packages.sury.org when sury.org has the server's suite (24.04 and 26.04 do).
4. Runs `cipi php upgrade` and prints the patch level of each version and of each Octane app.
5. Restarts every PHP-FPM service whose configuration passes `php-fpm -t`.

If the repository did not have the packages yet when the migration ran, the nightly 03:30 run installs them. To install them sooner, run `cipi php upgrade`.

---

## [5.6.2] — 2026-10-20

### Fixed — a failed PostgreSQL restore no longer empties the database

`cipi db restore <name> <file>` on a PostgreSQL database dropped the `public` schema before the dump was read. A truncated `.gz`, an empty file or a statement failing halfway through left the database empty or half imported, even when the command reported failure. The same path runs the database copy of `cipi app clone` and the database step of `cipi sync import`.

- **Wipe and import run in one transaction.** `COMMIT` is sent only after the whole dump has been read. Any failure closes the session without it, so the wipe rolls back and the database stays as it was.
- **An empty dump is refused.** A backup taken while `pg_dump` failed is a valid archive of nothing — `db_dump_database` sends `pg_dump`'s errors to `/dev/null` and gzips what is left — and the file's size cannot tell it from a real dump. The check runs on the stream in the preamble filter's own pass; without one non-blank line the filter exits 1, so no `COMMIT` follows and the wipe rolls back. The file is read once either way.
- **The new schema goes to the database owner**, not a role named after the database, which does not exist for databases created with `--user`.
- **`Restore failed` names gunzip on BSD too**, where gzip reports as `gunzip:` rather than `gzip:`.

Version 5.6.0 already stopped at the first failed statement, showed the error, rejected dumps that do not uncompress, and dropped preamble `SET` lines this server does not have. This release closes the gap where a failed restore could still leave PostgreSQL empty behind a failure message.

### Migration

None. The self-update copies `lib/db.sh`.

---

## [5.6.1] — 2026-10-15

### Fixed — `deploy.post` artisan steps never ran

Every `artisan` step declared under `deploy.post` failed with `bash: /usr/bin/php8.5artisan: No such file or directory`: the runner glued the PHP binary and `artisan` together without a space. `npm`, `composer`, `php` and the other runners were not affected. The steps now run as `/usr/bin/phpX.Y artisan …` from the live release, on `cipi deploy`, on the Git webhook and with `cipi yml post-deploy`.

### Fixed — a failed post-deploy step reports its exit code, and `abort` aborts

The log always said `post-deploy FAILED (0)`, because the exit code was read after the `!` that negated it. With `post_on_failure: abort` that 0 was also what the step returned, so the deploy did not fail. The log and the alert now carry the step's real exit code, and `abort` makes `cipi deploy` fail with it.

### Migration

None. The self-update copies `lib/yml.sh`; the next deploy runs the steps.

---

## [5.6.0] — 2026-10-15

Four suggestions from users, in one release: a guided `cipi app create`, the asset build asked at creation, the deploy key tested on the spot, and backup profiles that ship to several buckets. Two fixes come with them: a PostgreSQL restore that failed is no longer reported as done, and a `cipi.yml` cron expression with a newline no longer passes validation. Bitbucket Cloud and Azure DevOps, also suggested, have been supported since 5.2.3 (`cipi git bitbucket-token`, `cipi git azure-token`); the app create summary now names them in its deploy-key hints.

### Added — `cipi app create` starts with menus: type, runtime, database engine

The wizard asked for a username before anything else, and the choice that shapes everything — Laravel, custom, Node — existed only as flags (`--custom`, `--node=`, `--octane`). On a terminal, with no type flag, `cipi app create` now opens with numbered menus, the default pre-selected: Enter takes it, a number or the value picks another.

- **App type**: `laravel` (default), `custom`, or a Node app — `spa`, `static`, `ssr`.
- **Runtime** (Laravel): `fpm` (default) or `octane`, Laravel Octane (FrankenPHP), the same as `--octane`.
- **Database engine** (Laravel): MariaDB or PostgreSQL, the server default marked, asked right after the runtime and only when both engines are installed.
- A Node app asks for its framework (`vite` for spa; `next`, `nuxt`, `sveltekit`, `astro`, `remix` for ssr, or none with a start command of your own) or, for a static site, the build command and the output directory.

Then the details as before: username, domain, repository, branch, PHP version. Any type flag skips the menus. Without a terminal (the panel API, a script) every default applies and nothing is printed, so the non-interactive form is unchanged.

`cipi db create` asks the engine the same way: without `--engine`, on a terminal and with both engines installed, a menu — MariaDB or PostgreSQL, the server default (`cipi db default`) pre-selected — comes before the database name. A script or a server with one engine gets the default, as before.

### Added — the asset build is asked at creation

The build most Laravel apps need (`npm ci && npm run build`) could only be set afterwards, with `cipi app edit --node-build` or `deploy.node_build` in `cipi.yml`, so the first deploy shipped without compiled assets. The wizard now asks for it after the PHP version — **Build command**, empty for none — and `--node-build=CMD` sets it without a prompt. It is stored as `node_build`, written to `.deployer/node-build.sh`, run by the recipe inside every deploy after `composer install` and before the release goes live, and shown in the summary (`Build:`). The allowlist of the edit command applies: npm, npx, yarn, pnpm, bun or node, no shell syntax. Node apps keep `--build=`; custom apps have no build step. `deploy.post` in `cipi.yml` remains the place for steps that run after the release is live.

### Added — the deploy key is tested against the repository on the spot

`cipi app create` printed the deploy key, and the first deploy failed later with `Could not read from remote repository` when the key had never been added, the forge token had expired, or the branch did not exist. The key is now tested as soon as it is in place — `git ls-remote` as the app user, with the identity Deployer uses, the branch included — and the summary carries the result: `Repository reachable ✓ (branch main)`, `reachable, but it has no branch 'x'`, or `not readable with the deploy key`.

- **On a terminal**, when the repository is on a forge Cipi knows (GitHub, GitLab, Bitbucket Cloud, Azure DevOps, Cursor Origin) and the key cannot read it, Cipi says why and offers to **save the forge token** (none saved yet) or **replace it** (expired, or not covering this repository). With the token it registers the deploy key and the webhook, as `cipi git` does, and checks again. Declining, or a script, gets the exact commands: `cipi git <forge>-token <token> && cipi git refresh <app>`; for an unknown host, where to add the key and `cipi deploy <app> --trust-host=`.
- **`cipi app edit --repository=` and `--branch=`** run the same check, with the same offer.
- **`cipi git check [app]`** repeats it at any time: one app (with the token offer), or every app with a repository, exit 1 when one cannot be read. In `cipi help git` and tab-completion.
- A key the forge has just accepted can take a moment to serve: a refused read is tried once more after three seconds. A read that does not answer within 60 seconds counts as refused. The check never blocks the creation.
- The deploy-key hint in the summary names the place for the forge of the repository — GitHub, GitLab, Bitbucket, Azure DevOps, Origin, CodeCommit — instead of GitHub and GitLab only.

The app-created mail reports `Repository access` and `Build`.

### Added — backup profiles ship to several S3 buckets

`cipi backup configure` held one bucket, shared by every profile, so a copy on another provider, in another region or in a customer's own account was not possible. A server now has **named destinations** next to the default bucket.

- **`cipi backup destination add <name> --bucket= --key= --secret= [--region=] [--endpoint=]`**: another bucket with its own credentials, on any S3-compatible endpoint as for the default. Without flags the values are asked. The bucket is listed with those credentials **before** anything is saved: a destination that cannot be reached would fail every run of every profile naming it. Also `edit`, `show`, `test` (reach every bucket, or one), `list` (local, `s3` and every named one, with the profiles using each) and `remove` (refused while a profile still names it; the archives in the bucket stay, and Cipi stops pruning them).
- **A profile names any of them**: `--dest=local,s3,offsite`; in `cipi.yml`, `destinations: [s3, offsite]`. A name not configured on the server is refused by `profile add/edit` and blocks the `cipi.yml` plan, with the command to run.
- **Every run uploads the same layout** (`cipi/<profile>/<timestamp>/`) to each bucket, with the credentials of each. Retention deletes a run from every destination that holds it; `cipi backup list` shows on which it is; `verify` and `fetch` take the first destination that has the run when there is no local copy; orphaned archives are pruned on every bucket. A failed upload names the destination (`dest:offsite`).
- **The existing bucket is the default.** It stays in the top-level keys of `backup.json`, is `s3` in every profile, and keeps the credentials `cipi backup configure` wrote to `/root/.aws`. Named destinations live under `s3_destinations` and hand their keys to the AWS CLI per call. A server configured before this release carries on unchanged; `cipi backup configure` keeps the named destinations it finds, and `cipi backup status` lists them. `cipi help backup` and tab-completion know the commands.

### Fixed — a PostgreSQL restore that failed was reported as done

`cipi db restore <name> <file>` on a PostgreSQL database wipes the `public` schema and then feeds the dump to `psql` with `ON_ERROR_STOP=0`: psql went on after every failed statement and exited 0, so an incompatible or corrupted dump left the database **empty** while the command printed `'<name>' restored`. The same path runs the database copy of `cipi app clone` and the database step of `cipi sync import`.

- psql now runs with `ON_ERROR_STOP=1`: it stops at the first failed statement and exits non-zero, which the callers already handle (`Restore failed` and exit 1; a warning in clone and sync). The MariaDB client has always stopped at the first error, so both engines now behave the same.
- **The error is shown.** The client's output went to `/dev/null`, so `Restore failed` said nothing about what to fix. The first error line the client printed is now reported — `PostgreSQL restore: ERROR: relation "users" already exists` — for MariaDB as well.
- **A dump that does not uncompress fails too.** The restore pipelines run with their own `pipefail`: a truncated or corrupted `.gz` no longer counts as restored because `psql` was fed an empty input.
- **Dumps taken on a newer PostgreSQL keep restoring.** Stopping at the first error would have broken them: `pg_dump` 17 writes `SET transaction_timeout = 0;` in its preamble, which PostgreSQL 16 (Ubuntu 24.04) rejects as an unknown parameter, so the restore would have stopped on its first line with the database empty. That is a `cipi sync` from a 26.04 server to a 24.04 one, or a `cipi db restore` of a file made elsewhere. The preamble's `SET` lines whose parameter this server does not have (`pg_settings`) are dropped before `psql` sees them. Nothing past the preamble is touched: a `COPY` data line that happens to start with `SET` goes through as is. When the settings cannot be read, the dump passes unchanged.

A dump made with `pg_dump --clean` but without `--if-exists` now fails at its first `DROP TABLE` — Cipi has already emptied the schema — and says so, where before those errors were skipped and the import went on. Cipi's own dumps (`pg_dump --no-owner --no-acl`) are not affected.

### Fixed — a cron expression with a newline passed `cipi.yml` validation

The `cron:` validator of `cipi.yml` (`crons:` and `backup.profiles[].cron`) allowed `\s`, which matches a newline and a tab, not just a space. A double-quoted YAML value such as `cron: "0 0 1 1\n*"` passed — five fields, every character allowed — and was written as is into the app user's crontab, where the newline split the line in two and `crontab` refused the **whole** managed block: every scheduled command of the app stopped, from a file that comes from the repository. The same character class guarded `cipi backup profile add --cron=`.

- Only a plain space between fields, everywhere: a newline, a tab and trailing garbage (`0 0 * * *;id`) are refused with the usual `expected five cron fields` error. Valid five-field expressions (`*/5 0-6,18 * * 1-5`) are unchanged.
- The expression is stored with one space between fields, so the crontab line Cipi writes always reads the same as the one it compares against on the next `cipi yml plan`.

No migration: `crontab` itself refused a block containing such a line, so no installed app carries one.

### Fixed — lists lose their columns with long names

Every list printed its columns at fixed widths, sized for short values. An app name can be 32 characters, a backup profile `cernuscoinsieme-db-quarterly`, a database 64, a domain or a proxy upstream much more: the value pushed the rest of its row out of line, and the table no longer read as one.

- **Columns now take the width of their longest value**, the header included, with two spaces between them. Colour codes do not count towards the width, numeric columns of `cipi disk` stay right-aligned, and nothing is padded after the last column.
- **The lists that changed**: `cipi app list`, `cipi backup status`, `cipi backup profile list`, `cipi backup destination list`, `cipi db list`, `cipi disk` and `cipi disk db`, `cipi deploy <app> --audit`, `cipi git status`, `cipi ini list` and `cipi ini keys`, `cipi redirect list` and `cipi proxy list`, `cipi search list`, `cipi ssh apps`, `cipi ssl status` and `cipi ssl dns list`, `cipi sync list`, `cipi worker list`, `cipi health list`, `cipi notifications channel list`, and the account and config-file tables of the `cipi compliance report` evidence.
- One shared helper does it (`lib/table.sh`, loaded by `common.sh`). The lists built on fixed catalogs — notification triggers, monitor checks, compliance controls, token abilities, services — already fit their columns and are unchanged.
- The panel API parses `cipi db list` with any amount of whitespace between columns, so it reads the new layout as before. `cipi app list` loses the line of `━` under its header; the header is bold.

No migration for this release: a server configured before it keeps working as it is.

---

## [5.5.2] — 2026-10-09

### Changed — `cipi disk` is available to the panel API

`cipi disk` and `cipi disk db` were the only host insights still CLI-only. The panel API ([cipi/api](https://github.com/cipi-sh/api) ≥ 1.33.0) now serves the same figures, read-only: `GET /api/disk` (the filesystem `/home` is on, then every app with files, database, total, percentage of the disk, soft limit and whether it is over) and `GET /api/disk/dbs` (every database of every installed engine, in MB), both behind the new token ability `disk-view`. `cipi-cli disk` and the Server → Disk tab of the GUI read them. Sizes are still measured when asked, so a request on a server with large apps takes a few seconds.

Nothing changes in what `cipi disk` prints or measures. Setting a limit (`cipi app limits <app> --disk=`) was already in the API (1.32.0).

### Fixed — `cipi.yml` uses the same deploy names as `cipi app deploy-config`

The file said `deploy.snapshot`. The command prints and stores `predeploy_snapshot`. The file now uses `predeploy_snapshot`. A file that still says `snapshot` is read as before.

`deploy.node_build` is the asset build (`cipi app deploy-config --node-build`, for example `npm ci && npm run build`). It runs inside the deploy, after `composer install` and before the release goes live. `deploy.post` runs only after the release is already serving, so it was the wrong place for that build, and `cipi yml generate` was suggesting `npm run build` there. Generate and `cipi yml example` now show `node_build`. `false` removes the build. A Node app declares its build as `node.build`; putting `deploy.node_build` on a Node app blocks the plan.

### Fixed — `cipi yml apply` removes backup profiles the file dropped

Renaming a profile in `cipi.yml` created the new one and left the old one on the schedule. Profiles this file created (recorded on the app as `backup_profiles`) that the file no longer names are removed. The archives stay; `cipi backup prune` ages them out with whatever retention the remaining profiles still have. A profile created with `cipi backup profile add` is left alone unless the file names it.

A new profile that does not say `destinations` is written where a copy can actually land: S3 when a bucket is configured, this server otherwise. Before, the stored default was S3, and every run failed when there was no bucket.

Declaring `backup:` when backup was never configured, with every profile staying on this server, initialises a local-only configuration (an empty bucket, no server-wide `default` profile) instead of refusing the plan.

### Changed — `cipi yml generate` can write the file

The command still prints the file, which is why `cipi yml generate myapp` left nothing on disk. `--save` writes `/home/<app>/cipi.yml` (outside the release, so the next deploy does not wipe it). `--save=PATH` writes that path. `--force` overwrites. Apply keeps reading the copy committed in the repository.

### Fixed — a failed automatic `cipi.yml` apply shows up on the deploy

With `cipi yml auto <app> on`, apply runs after a successful deploy. A blocked or invalid file was written to the deploy log, and a separate alert was sent only when notifications were configured, so the "deploy succeeded" mail said nothing about it. That mail (from `cipi deploy` and from the Git webhook) now carries one line: applied, already matches, no file in the release, or not applied and why. The deploy itself still succeeds — the code is live either way.

### Migration

`lib/migrations/5.5.2.sh` regenerates `/etc/sudoers.d/cipi-api` so `www-data` may run `cipi disk` and `cipi disk *` (`--json`, `db --json`). Nothing else changes on the server; nothing is deployed.

---

## [5.5.1] — 2026-10-07

### Fixed — wildcard certificates were issued but never installed

`cipi ssl install <app> --dns=cloudflare --wildcard` obtained the certificate and then stopped with:

```
Could not install certificate
Missing command line flag or config entry for this setting:
Which server blocks would you like to modify?
[ERROR] Certificate issued but nginx install failed.
```

Cipi put a certificate into a vhost with `certbot install --nginx`. For a wildcard name (`*.example.com`) certbot's nginx installer **always** asks which server blocks to modify, whatever the vhost contains, and `--non-interactive` cannot answer that question. So every certificate holding a wildcard — `--wildcard`, or an app with a `*.example.com` alias — failed at that step. The same call ran after every vhost regeneration (alias, www, basic auth, redirects, proxies, Octane, Reverb, suspend, PHP), silently (`|| true`), so the app could end up with a valid certificate on disk and no HTTPS at all. Behind the Cloudflare proxy that is the classic trap: HTTPS works only with SSL mode **Flexible**, and Flexible loops forever as soon as an HTTPS redirect is in place.

**Cipi now writes the HTTPS server block itself.** certbot only issues and renews certificates (`certbot certonly`); it never edits an app vhost again.

- `_create_nginx_vhost` writes the plain-HTTP vhost as before, then — when the app has a certificate — its HTTPS form: every server block moves to `:443` with `ssl_certificate`, `ssl_certificate_key` and `include /etc/nginx/snippets/cipi-ssl.conf` (TLS 1.2/1.3, Mozilla intermediate ciphers), and one `:80` block answers **every** name of the vhost with `301 https://$host$request_uri`. ACME challenges stay reachable on `:80`. Every regeneration therefore keeps HTTPS by itself, and nothing is put back afterwards.
- Tenants of a wildcard app are redirected to HTTPS too. certbot's own redirect block listed only the names it had been given and answered `404` to every other host, i.e. every tenant.
- Apps published through the Cloudflare tunnel keep serving on `:80` (cloudflared talks HTTP to the origin): their blocks listen on `:80` and `:443`, without a redirect, as before. `force_https: "false"` does the same.
- **Cloudflare Origin CA** (`cipi zt origin-cert`) goes through the same path, so it works on an app that never had HTTPS. Before, the certificate was only saved, with a note to re-run the command after a `:443` block appeared — and the next vhost regeneration dropped it again.
- `cipi ssl force <app>` sets `force_https` and rewrites the vhost; no certbot call.

### Fixed — certificate names Let's Encrypt refused

- An app with a wildcard alias issued over DNS-01 sent the wildcard **and** the names it covers (`*.example.com` + `www.example.com`), which Let's Encrypt rejects as redundant. The list is now built once (`cert_names_for`): primary and aliases, plus `*.<apex>` for `--wildcard`, without the names a wildcard of the list already covers. A name two labels down (`a.b.example.com`) stays, since a certificate wildcard covers one label only.
- The names reach certbot as an array: `*.example.com` can no longer meet pathname expansion.
- More than 100 names is refused before certbot runs, with a hint that one wildcard alias covers every subdomain.
- `--wildcard` is remembered (`ssl_wildcard` on the app), so a later reissue keeps `*.<apex>`; `--no-wildcard` drops it. `--wildcard` without DNS-01 is now an error instead of being ignored.
- When the certificate covers `*.<apex>` but the app does not serve it, the install says so: the certificate does not route anything, `cipi alias add <app> '*.<apex>'` does.

### Fixed — a DNS-01 certificate is reissued over DNS-01

`cipi ssl install <app>` without `--dns` always used HTTP-01. On an app whose certificate was issued over DNS-01 — `cipi alias add` itself suggested running it — certbot replaced the names of the lineage, dropping the wildcard, and its renewals moved from the Cloudflare token to port 80. It now reissues over DNS-01 with the account the certificate was issued with, and says so. `--http` goes back to HTTP-01 on purpose. The panel API and MCP, which call `cipi ssl install <app>` without flags, get the same behaviour.

### Fixed — renewals

- **nginx reloads after every renewal.** certbot.timer (twice a day, from the Ubuntu package) renews certificates without the post-hook of Cipi's weekly cron, so after it renewed a DNS-01 certificate nothing reloaded nginx, which kept serving the old certificate until it expired. A deploy hook, `/etc/letsencrypt/renewal-hooks/deploy/cipi-reload-nginx` (`nginx -t -q && systemctl reload nginx`), now runs after every renewed certificate, however the renewal was started.
- **The weekly cron no longer passes `--nginx`** to `certbot renew`. On the command line it overrides what each certificate was issued with, so a DNS-01 wildcard would have been renewed over HTTP-01 — which cannot validate a wildcard — whenever the cron, and not the timer, got to it first. Every certificate now renews the way it was issued.

### Added — `cipi ssl status` per app

After the certificate list, every app with what it is served with — Let's Encrypt HTTP-01, Let's Encrypt DNS-01 with the Cloudflare account, Cloudflare Origin CA, or HTTP only — and the names it serves that its certificate does **not** cover. A browser shows those as not secure, and Cloudflare in Full (strict) answers 526 for them. `cipi alias add` and `cipi www add` say whether the new name is already covered, or which command adds it (HTTP-01, DNS-01 for a wildcard, Origin CA).

### Fixed — `cipi app list` showed every PHP-FPM app as Octane

The list is read with `IFS=$'\t'`, and tab is IFS whitespace: the empty Octane column was folded into the next one, so every app without Octane read `-` as its Octane server. It was listed with runtime `octane` and a red dot (the status check looked for a `<app>-octane` Supervisor program). Only the list was wrong — the apps ran on PHP-FPM. Empty columns are now emitted as `-`.

### Changed — `cipi app create` says to add the deploy key before deploying

When the Git provider is not configured with a token, the summary prints the deploy key and then `Next: … cipi deploy <app>`, and the first deploy fails because the repository does not know the key yet. The key is now flagged as a required step before the first deploy, with where to add it on GitHub and GitLab.

### Migration

`lib/migrations/5.5.1.sh`:

1. Writes the certbot deploy hook that reloads nginx.
2. Removes `--nginx` from the `certbot renew` line of root's crontab.
3. Writes `/etc/nginx/snippets/cipi-ssl.conf`.
4. Apps whose certificate renews over DNS-01 (its renewal config names a Cloudflare credentials file) but are not recorded as DNS-01 — the install stopped at the `certbot install` step — get `ssl_dns_provider` and `ssl_dns_account`; a certificate issued with `--wildcard` gets `ssl_wildcard`. The next `cipi ssl install` then keeps DNS-01 and the wildcard.
5. Rewrites, with the HTTPS block written by Cipi, the vhost of every app that has a certificate and: a wildcard name on it, a wildcard name among its domains, a Cloudflare Origin CA certificate, or no HTTPS in the vhost at all. One app at a time, with `nginx -t` after each: the previous file is kept in `/var/lib/cipi/vhost-backup-5.5.1` and put back if nginx refuses the new one. Other apps keep their certbot-written vhost until it is next regenerated (any alias, www, basic auth, redirect… change), which switches it.

No certificate is requested or renewed, nothing is deployed.

---

## [5.5.0] — 2026-10-01

### Fixed — Laravel app logs were rotated twice and never expired

`cipi app create` wrote `LOG_CHANNEL=daily` into every Laravel app's `.env`, so Laravel named one file per day (`laravel-2026-09-24.log`). The `cipi-app-logs` logrotate rule then rotated `storage/logs/*.log` on top of that, with `copytruncate`. Each daily file was rotated exactly once, a day or two after it was written:

- its content moved to `laravel-<date>.log.1`, which was **never compressed** (`delaycompress` waits for a second rotation, and an empty file is not rotated again) and **never deleted** (`rotate 365` counts rotations per file, and every date is its own file), so the 12-month retention did not apply to Laravel logs;
- an empty `laravel-<date>.log` stayed behind, and that is the file `cipi app logs <app> --type=laravel` and the panel read: the log looked empty while the entries sat in the `.log.1` next to it;
- Laravel's own pruning never saw the `.log.1` files.

Apps now log to a single `storage/logs/laravel.log`, and logrotate alone rotates it: daily, compressed from the second day, 365 rotations.

- **New apps**: `shared/.env` is created with `LOG_CHANNEL=single`.
- **logrotate** (`/etc/logrotate.d/cipi-app-logs`): the Laravel pattern is now `storage/logs/*[!0-9].log`, which leaves out any log whose name ends in a date. An app that sets `LOG_CHANNEL=daily` again on purpose gets what Laravel does by itself: one file per day, pruned after `LOG_DAILY_DAYS`. Every other `.log` in `storage/logs` (and `laravel.log`) is rotated as before.
- **`cipi sync import`**: an `.env` exported by a server still on `daily` is switched to `single`, and dated logs that arrive with `--with-storage` are folded into `laravel.log`.

### Added — `cipi firewall attempts`: how many failed SSH logins ban an address

fail2ban has banned an address after **3** failed SSH logins (within 1 hour, for 24 hours and longer at each repeat, up to 7 days) since 4.3.0, and the only way to change that number was to edit `/etc/fail2ban/jail.local` by hand — a file Cipi owns.

- **`cipi firewall attempts`** shows the threshold fail2ban is running with, the counting window and the ban time, and whether the value is the default.
- **`cipi firewall attempts <1-100>`** sets it. **`cipi firewall attempts default`** goes back to 3.
- The value is written to `/etc/fail2ban/jail.d/cipi-attempts.local` (`[sshd] maxretry`). fail2ban reads `jail.d/*.local` after `jail.local`, so the value wins and no update resets it. `jail.local` itself is not edited.
- The configuration is checked with `fail2ban-client -t` before the reload. If fail2ban refuses it, the previous state is put back and nothing changes. With fail2ban stopped the value is saved and applies when it starts.
- Only the `sshd` jail changes. Window, ban time and the `recidive` jail stay as they are. `1` is accepted, with a warning: one mistyped password then bans its owner.
- CLI only (root), logged in `cipi.log`. `cipi compliance report` adds the drop-in to its fail2ban evidence. README documents the defaults.

Servers keep the default of 3 until the command is used: the migration does not touch fail2ban.

### Added — `cipi disk`: disk usage of the server and of every app

`cipi status` printed one line for `/`, and `cipi monitor` only says that the disk is filling up. Neither says which app takes the space.

- **`cipi disk`** prints every local filesystem (size, used, free, use %) and then every app, largest first: **files** (the app's home: releases, shared storage, logs), **database**, **total**, and the **percentage of the disk** that holds `/home`. Two closing rows give all apps together and everything else (system, packages, logs, local backups, other databases).
- The database figure covers the database named after the app and, when `shared/.env` points at another one, the one in `DB_DATABASE`. The size is what the database server reports (`information_schema` for MariaDB, `pg_database_size` for PostgreSQL); for MariaDB it is compared with the database's directory in the server's data dir and the larger of the two is used. If the server does not answer, the directory alone is measured. Custom and Node apps have no database and show 0.
- Sizes below 0.01 GB are printed in MB (`4.2 MB`), so a small database does not read as `0.00 GB`. `--json` carries the exact `files_kb`, `database_kb` and `total_kb` next to the rounded GB.
- **`cipi disk --json`** returns the same figures for scripts.
- Sizes are measured with `du` when the command runs: nothing is stored, and a server with large apps takes a few seconds. Read-only, root CLI. `cipi help server` and tab-completion know it.

### Added — `cipi disk db`: every database, in MB

Next to the per-app figure there is a listing of the databases themselves, per engine, for every engine installed on the server. It shows what the app table cannot: databases that belong to no app, and the engines that are not SQL.

- **MariaDB** — one row per database. The size is the larger of what the server reports (`information_schema`) and the database's directory in the server's data dir, since the files include space the server has not handed back. Empty databases are listed too. These are the same figures the DATABASE column of `cipi disk` uses.
- **PostgreSQL** — one row per database (`pg_database_size`).
- **Valkey** — one row per logical database (`db0`, `db1`, …) with its number of keys. Valkey does not know the size of a single database, so the size is the instance's: memory in use and files on disk. The password reaches `valkey-cli` through the environment, not the command line.
- **Meilisearch** — one row per index with its number of documents, and the size of its documents where the installed version reports it. The total is the `data.ms` directory.
- Every engine closes with its size on disk as a whole (data directory, logs included). An engine that is installed but does not answer gets a note and still shows that total; an engine that is not installed is left out. `cipi disk db --json` returns the same figures.

### Added — soft disk limit per app, with an alert

No app has a limit unless one is set: the default is unlimited, on new and existing servers alike.

- **`cipi app limits <app> --disk=<GB>`** (e.g. `10`, `2.5`) sets a limit for the app's files and database together, the TOTAL of `cipi disk`; **`--disk=none`** removes it. The command reports what the app uses now and warns if it is already over. Setting only `--disk` does not rebuild the FPM pool or restart workers.
- **It is soft.** Nothing is blocked when the limit is passed and the app keeps working. The limit is a threshold for a notification.
- **New monitor check `app_disk`**, on by default like the others. An app at **90%** of its limit raises a warning, an app over it a critical alert, and a recovery follows when it is back under, with the usual reminder every 4 hours in between. Each app has its own alert state, so a second app going over is not hidden behind the first. Trigger `monitor_app_disk`, through email and every configured channel.
- **Cost.** Only apps with a limit are measured, and a measurement is reused for 30 minutes, so the 5-minute cron does not walk the homes every time. A manual `cipi monitor` measures afresh. `cipi monitor set app_disk --warn=90 --minutes=30` changes both; `cipi monitor disable app_disk` turns the check off.
- **`cipi disk`** has a `LIMIT` column (`10 GB (64%)`, `over` once passed) and `--json` adds `limit_gb`, `limit_percent` and `over_limit` to every app.
- The limit is stored next to the app as `disk_limit_gb`, not inside `limits`: that object is what `cipi.yml` reconciles, and an app's repository must not be able to raise the space its server grants it. `cipi sync` carries it with the app.
- A hard limit (filesystem quotas) is deliberately not part of this: it cannot cover the database, needs quotas enabled on the filesystem, and takes a site down when it is reached.

The whole-server disk alert is not new and did not change: the `disk` check has warned at 80% and gone critical at 90% of any filesystem since 5.3.0, on by default. README now states those defaults.

### Fixed — tab-completion did not work where cipi is actually typed

Completion has been installed since 5.2.0, but in three everyday situations `<Tab>` did nothing:

- **`sudo cipi …`** — how the `cipi` user runs every command. It relied on the sudo completion of the `bash-completion` package, which `setup.sh` installs only since 5.2.0. Without the package sudo has no completion and `<Tab>` offered file names. The script now brings its own for that case (`_cipi_sudo_complete`): it skips sudo's options, completes `cipi` as the command even though the binary is root-only, and hands the rest of the line to the cipi completion. With `bash-completion` loaded nothing changes, and if it is loaded later the line is handed back to it.
- **Non-login shells** — `sudo -s`, `su`, tmux, screen. The loader lived only in `/etc/profile.d`, which those shells do not read. Root and the `cipi` user, the two who can run cipi, now also get a loader in `~/.bashrc`: added once, existing content untouched, active in interactive shells only.
- **App names for the `cipi` user** — they came from `/etc/cipi/apps-public.json`, which only root (or the `cipi-api` group) can read, so `sudo cipi deploy <Tab>` offered nothing. When the file is not readable the names now come from the members of the `cipi-apps` group, which every user can list.

New servers get all of this from `setup.sh`. Existing servers get it from the next `cipi self-update`, which already rewrites the completion files on every run: no migration step, no package to install. A shell that is already open needs to be reopened.

### Added — `cipi ssh apps`: SSH/SFTP access of app users, per app or for all

Every app user can log in over SSH and SFTP with its password, and there was no way to turn that off short of editing `sshd_config` by hand.

- **`cipi ssh apps`** lists every app user with its access, `enabled` or `disabled`, and what new apps get. `--json` for scripts.
- **`cipi ssh apps disable <app>`** / **`enable <app>`** changes one app user.
- **`cipi ssh apps disable --all`** / **`enable --all`** changes every app user, whatever the single settings were, and sets what apps created afterwards get (`cipi app create`, `cipi sync import`). After a `disable --all`, single users can still be enabled one by one.
- **Disabled means no login from another machine.** Logins from the server itself stay allowed, because Deployer reaches the app user over `ssh localhost`: deploys, webhooks and rollbacks keep working. Sessions already open stay open until they close. The `cipi` user and `root` are refused by the command.
- **How.** The state is membership of the group `cipi-nossh`. One rule at the end of `/etc/ssh/sshd_config` (`Match Group cipi-nossh Address *,!127.0.0.1,!::1` → `DenyUsers *`) denies that group from every non-local address. It is added the first time a user is disabled: on a copy that `sshd -t` validates before it replaces the live file, followed by a reload, not a restart; a rejected copy changes nothing. After that, enabling or disabling a user is only a group change, with no rewrite and no reload.
- After a `disable` the command asks sshd itself (`sshd -T -C`) whether the rule applies to the user from outside and not from localhost, and warns if it does not.
- Default: every app user has access, on new and existing servers. Nothing changes until the command is used. Changes are logged and notified (trigger `app_ssh_access`). CLI only (root).

### Added — several Cloudflare accounts for DNS-01 certificates

`cipi ssl dns set` stored one Cloudflare token, in one file, for the whole server. A wildcard certificate needs a token of the account that holds its zone, so a server hosting domains of clients with their own Cloudflare accounts could serve only one of them. Setting a second token overwrote the first, and the certificates issued with the first then stopped renewing.

- **`cipi ssl dns set --name=NAME --token=TOKEN`** adds a named account, any number of them. Without `--name` it is the `default` account, in the same file as before (`/etc/cipi/cloudflare.ini`): servers with one token need to change nothing. Named accounts are stored next to it, one file each in `/etc/cipi/cloudflare/`, root-only. Running it again on an existing name replaces the token (rotation).
- **`cipi ssl install <app> --dns=cloudflare --account=NAME [--wildcard]`** issues with that account. Without `--account` the app keeps the account its certificate was last issued with, else `default`. The account is stored on the app and named in the log and the notification. An account that is not configured is refused before certbot runs, with the list of the ones that are.
- **Renewals need nothing.** certbot records the credentials file in each certificate's renewal config, so every certificate renews with the token of its own account.
- **`cipi ssl dns list`** shows every account with the certificates that renew with it (`--json` too). Tokens are never printed. **`cipi ssl status`** adds the account next to each DNS-01 certificate.
- **`cipi ssl dns remove <NAME>`** removes an account, and refuses while a certificate still renews with it: without its token that certificate would fail to renew, silently, until it expired.
- Account names are lowercase letters, digits, `-` and `_`. The credentials file is created with a umask that keeps the token unreadable by others even while it is written; before, it was world-readable for an instant inside `/etc/cipi`.
- When issuance fails the error now says which account was used and that it must hold the zone.

### Fixed — installer: a container was reported as a wrong Ubuntu version

`setup.sh` compared the Ubuntu release with `bc`, which the same script installs only later. On an image without `bc` — container images above all — the comparison failed for every release, and the installer stopped with `requires Ubuntu 24.04+ (found: 24.04)`. In a container that hid the real reason: Cipi is not supported on shared-kernel virtualization.

- **The environment is checked first and named.** `systemd-detect-virt --container` where it exists, otherwise `/.dockerenv`, `/run/.containerenv`, a Microsoft or OrbStack kernel, `/proc/vz` without `/proc/bc`, and `container=` in PID 1's environment. The error says what was found (OpenVZ / Virtuozzo, LXC, Docker, Podman, WSL, OrbStack, systemd-nspawn, or the raw type), why Cipi cannot run there, and what to use instead: full virtualization (KVM, VMware, Hyper-V, Xen HVM) or bare metal. Full VMs and bare metal are not affected.
- **The version check no longer needs `bc`** (`sort -V`), so a minimal image of a supported release on a real VM passes.
- README requirements now state the virtualization requirement.

### Migration

`lib/migrations/5.5.0.sh`, for every Laravel app (custom and Node apps are not touched):

1. Rewrites `/etc/logrotate.d/cipi-app-logs`.
2. `shared/.env`: `LOG_CHANNEL=daily` becomes `single`, and so does a `daily` inside `LOG_STACK`. Any other channel (`stack`, `stderr`, `slack`, …) is left as it is. The rewrite runs as the app user and goes through a copy that replaces the `.env` in one rename, with the same owner and mode: the file is never truncated in place, so a write that fails (a full disk) leaves it exactly as it was. An `.env` the app user cannot rewrite is reported with a warning.
3. Where the `.env` changed, so that no process keeps the old channel in memory:
   - `artisan config:cache` as the app user, if the current release has a cached config. Other `.env` edits that were waiting for a deploy become active with it.
   - SIGTERM to the app's **running** Supervisor programs (queue workers, Horizon, Octane, Reverb). They finish the job in hand and Supervisor starts them again; stopped programs stay stopped. Octane and Reverb drop their connections for the few seconds of the restart, as on a deploy.
   - one `systemctl reload` of PHP-FPM per PHP version in use by those apps.
4. Folds the dated files into `laravel.log`, oldest first: `laravel-<date>.log`, `.log.N`, `.log.N.gz` and the empty stubs. It runs as the app user. A file is removed only after its content is in `laravel.log`; an existing `laravel.log` is appended to, never replaced; a file a process still has open, or an archive that cannot be read, is left where it is and named in the output. The history then leaves through the normal rotation.

The migration needs free disk space for one uncompressed copy of an app's dated logs while it folds them; if that fails, the app's files are left as they were. A second run finds nothing to do.

---

## [5.4.1] — 2026-09-17

Opens redirects, proxies and Node app management to the panel API. The commands themselves exist since 5.3.1 (`cipi redirect`, `cipi proxy`) and 5.4.0 (`cipi node`); until now they were CLI-root only, so a panel (cipi/api ≥ 1.20.0) could not offer them.

### Changed

- **Panel API sudoers** (`/etc/sudoers.d/cipi-api`): `www-data` may now run `cipi redirect set|enable|disable|unset|add|remove|list`, `cipi proxy add|remove|list` and `cipi node list|status|restart`. Every rule is the usual exact command line, nothing broader.
- **What deliberately stays CLI-root:** Node runtime management (`cipi node install|default|upgrade|remove`), `cipi search install|upgrade|key-rotate`, `cipi package install|remove` and every `zt` mutation — installing software on the server is not something a web panel should be able to do, compromised or not. The redirect/proxy validation is the CLI's own (loops, collisions, reserved paths, loopback and metadata upstreams), so the panel gets exactly the same refusals.

### Migration

`lib/migrations/5.4.1.sh`: regenerates `/etc/sudoers.d/cipi-api` and checks it with `visudo -cf` afterwards, warning if it does not validate. Nothing is deployed, reloaded or restarted.

---

## [5.4.0] — 2026-09-17

### Added — Deploy audit ledger (every deploy, whatever started it)

Until now only `cipi deploy` and the webhook wrapper wrote deploy banners, into a log the app user owns. A deploy started any other way left no record: cipi/agent running `dep` inside the app, the panel, or `dep deploy` typed over SSH. The one thing all of these share is the app's Deployer recipe, so the record is written from there.

- **`/usr/local/bin/cipi-deploy-audit`** (root, reached through one per-app sudoers rule) is called by the recipe after `deploy:symlink` (published), on `deploy:failed` (failed) and after `rollback`. Custom apps: after `deploy` and on its failure. The hook runs with `runLocally`, so the process chain of whoever ran `dep` stays visible. A missing helper or rule never fails a deploy.
- **Root does not take the caller's word for anything.** From `/proc` it reads the release `current` points at, its commit (Deployer's `REVISION`, or `htdocs` HEAD for custom apps) and Deployer's own `releases_log` entry. From the process chain it reads the **origin**: `cipi-cli` (trigger `cli`, `rollback`, `auto-rollback`, `sync`), `panel` (`cipi deploy` started by www-data), `webhook`, `app-web` (PHP-FPM), `app-queue`, `ssh`, `cron` or `root-shell`. It also records the **operator** (audit login uid, set by PAM and not changeable by the user), the SSH client **IP** and the chain itself.
- **Claims are kept apart.** What only the app can say goes under `claimed`, e.g. who pressed deploy in an MCP client. `cipi-app-deploy` now reads it from the trigger file: the cron moves `~/.deploy-trigger` to `~/.deploy-trigger.run` instead of deleting it, and the file may carry `source`, `actor`, `ip`, `ref` and `request_id` as JSON or `KEY=VALUE`. Code that runs `dep` in-process can set the same `CIPI_DEPLOY_*` environment variables. A known `source` also names the trigger in `deploy.log` (`trigger=mcp`).
- **`/var/log/cipi/deploys.jsonl`**, root-only, one JSON line per event. Each line carries its sequence number and the SHA-256 of the line before it, and is also sent to syslog (`cipi-deploy`), so forwarding keeps a copy off the server. Repeated calls for a release already recorded are ignored.
- **`cipi deploy <app> --audit [--days=90] [--json]`** — the app's records.
- **`cipi compliance deploys`** now uses the ledger. It **fails** when the hash chain is broken. It **warns** when an app's `deploy.php` lacks the hook (edited by hand), when an app's sudoers lacks the rule, or when Deployer's `releases_log` has a release the ledger never saw. Only releases since auditing began count (`/var/lib/cipi/deploy-audit-since`). Evidence: `deploy-audit.jsonl`, `deploy-audit.tsv`, `deploy-audit-chain.txt`, `deploy-audit-hooks.txt`, `deploy-audit-unaudited.tsv`, plus the existing `deploys.tsv` from the banners. Without the ledger (not yet updated) the control warns instead of passing.
- **Honest about gaps.** The chain proves that nothing before the newest record was changed or removed. Root can still rewrite the newest records or the whole file, and the report says so: the syslog copy forwarded off the server is the independent one. The ledger records deploys, not every file change: an app user can still edit `current/` over SFTP (covered by `cipi scan` integrity) or remove the hook from their own `deploy.php` (flagged by compliance and cross-checked against `releases_log`).

### Added — Node frontend apps (`cipi app create --node`) and Node runtimes (`cipi node`)

Until now a React/Vue SPA could only be a `--custom` app serving a build committed to git. It had no build step, and client-side routes returned 404 on reload. SSR frameworks had no way to run at all. Node apps are a new app type with the same lifecycle as Laravel ones: releases, rollback, webhook, SSL, basic auth, redirects/proxies, audit ledger.

- **`cipi app create --node=spa|static|ssr [--framework=next|nuxt|sveltekit|astro|remix|vite]`** with `--node-version=22|24`, `--build=`, `--start=` (SSR), `--output=` (spa/static) and `--health-path=` (SSR). Presets fill in each framework's defaults; explicit flags win. Next.js starts with `next start -H 127.0.0.1`.
  - **spa**: nginx serves `current/<output>`, unknown paths fall back to `/index.html`, `assets/ _astro/ _nuxt/ _app/immutable/ static/` are `immutable`, and `*.html` is `no-cache`.
  - **static**: the same without the fallback (`$uri.html`, then a real 404 with `/404.html`).
  - **ssr**: nginx proxies to an upstream (`/etc/nginx/conf.d/cipi-node-<app>.conf`) with WebSocket upgrade and `X-Forwarded-*` headers.
- **Blue/green deploys** (`/usr/local/bin/cipi-node-switch`, root, one sudoers rule per app). The recipe calls it before `deploy:symlink`:
  - the release starts on the idle Supervisor program (`<app>-node-blue` / `<app>-node-green`, each on its own localhost port in 3100–3999, in `/etc/supervisor/conf.d/<app>-node.conf` so `cipi-worker restart` cannot bounce both);
  - it must answer below 500 on the health path within 60 s;
  - then the upstream moves (`nginx -t`, reload) and the old slot stops after a short drain.
  - A process that exits or never answers is stopped, the old slot keeps serving and the deploy fails before `current` moves. `dep rollback` switches back the same way.
  - Only the release path comes from the caller, and it must be a release of that app. Ports, start command, Node version and health path come from `/var/lib/cipi/node/<app>.json`, which only root writes.
- **`cipi-node-run`** (app user) reads `.env` as `KEY=VALUE` data and never sources it. `PORT`/`HOST` cannot be overridden, `HOST`, `HOSTNAME` and `NITRO_HOST` are forced to 127.0.0.1, and the start command is executed as argv with no shell. Start commands are limited to a Node runner (`node npm npx pnpm yarn bun`) plus plain arguments.
- **Recipe** (`lib/deployer/node.php`): installs dependencies from the lockfile (`npm ci`, `pnpm install --frozen-lockfile`, `yarn install --immutable|--frozen-lockfile`, `bun install --frozen-lockfile`; `npm install` with a warning when there is no lockfile). It then builds with `NODE_ENV=production` and telemetry off, and for spa/static checks that `<output>/index.html` exists. `shared/.env` is a shared file, so frameworks read it at build time and SSR servers at runtime.
- **Node runtimes** — `cipi node install|list|upgrade [--restart]|remove <major>`. Official nodejs.org builds (x64/arm64) are checked against `SHASUMS256.txt`, unpacked to `/opt/cipi/node/v<version>` and exposed as `/opt/cipi/node/<major>` through an atomic symlink, with corepack enabled for pnpm/yarn. Even (LTS) majors only; a major in use cannot be removed. The NodeSource Node 20 used by Laravel asset builds is untouched. `cipi yml` `deploy.post` npm/node steps use the app's major (from `~/.deployer/node.json`).
- **Webhooks without cipi/agent** — `/cipi/webhook` goes to `/usr/local/share/cipi/webhook.php` through an on-demand PHP-FPM pool running as the app user (`open_basedir` = home + receiver, `exec`-family functions disabled, 2 MB body, POST only, never behind basic auth). It verifies GitHub and Bitbucket HMAC-SHA256 and GitLab/Azure tokens, deploys only pushes to the app's branch, and writes the pusher, delivery id and commit into the trigger file, which the audit ledger records under `claimed`. Git providers get the webhook registered automatically, and `cipi git refresh` covers Node apps.
- **Server-wide Node for Laravel apps too** — `cipi node default <major>|system`:
  - **`<major>`** installs the major if needed and links `node npm npx corepack pnpm pnpx yarn yarnpkg` from `/opt/cipi/node/<major>/bin` into `/usr/local/bin`, which comes before NodeSource's `/usr/bin` on the PATH of SSH sessions (Deployer), sudo (`secure_path`, `cipi app run`) and app `.bashrc`. Laravel `--node-build` asset builds, `cipi app run <app> npm …` and `cipi.yml` `deploy.post` all use it from their next run.
  - The links point at the major, not at a patch, so `cipi node upgrade` updates every app on the default.
  - **`system`** removes only Cipi's links and falls back to the NodeSource package, which is never removed.
  - A file in `/usr/local/bin` that Cipi did not create (a global pnpm, a hand-installed node) is left alone and named in a warning.
  - `cipi node list` marks the default. New Node apps start on it unless `--node-version` says otherwise. The default major cannot be removed. Changing it sends a `node_default` notification.
- **Pin one Laravel app** — `cipi app edit <app> --node-version=24` keeps that app on its own major whatever the default is; `--node-version=default` follows the server again. Its `node-build.sh` exports that major's PATH, `cipi app run` and `deploy.post` use it too, and `cipi app show` says whether the app is pinned or on the server default. `cipi.yml` `deploy.post` from cron now has `/usr/local/bin` on PATH.
- **Per-app commands**: `cipi node status|restart|logs <app>` (restart is blue/green, so no downtime). `cipi app edit <app>` accepts `--build= --start= --output= --health-path= --node-version= --node=spa|static|ssr`. `cipi app env` works for Node apps. `app show`/`app list` show the mode and slots, and `app delete` stops and removes both slots, the upstream and the state.
- **Not yet**: `cipi sync` skips Node apps with a message, and `cipi app clone` refuses them, as it does custom apps. Databases are not created with the app: use `cipi.yml` `databases:` or `cipi db`.

### Added — `cipi.yml`: www redirect, basic auth, redirects, proxies, search

- **`app.www: to-root | from-root | none`.** The other name of the pair must be in `app.aliases` when both are declared, and a declared alias list that drops a name the current redirect needs is refused at plan time instead of failing halfway through the apply. Clearing runs before the aliases are reconciled; setting runs after.
- **`app.basic_auth`** — `users:` as names or `{name, password_hash}`, or `basic_auth: false`. **No password in the repository:** a name-only user keeps the password already set on the server (`cipi basicauth enable <app> --user=NAME`); a user the server does not know blocks the plan. `password_hash` accepts only bcrypt (cost 10+) or SHA-512 crypt; apr1/MD5 is refused. Server users not listed are removed. `cipi yml generate` emits user names only, never hashes.
- **`redirect`** (`to`, `code`, `keep_path`, `enabled`; `enabled: false` alone removes it), **`redirects[]`** (`from`, `to`, `code`, `keep_path`) and **`proxies[]`** (`prefix`, `upstream`, `strip_prefix`, `preserve_host`, `timeout`, `buffering`). A declared list replaces the current one. Every rule goes through the same validation as `cipi redirect` / `cipi proxy` (loops, collisions, reserved paths, Reverb, charset), checked against the whole declared set, so a redirect and a proxy on the same prefix collide in the plan. The routes apply as one change: one vhost regeneration, one `nginx -t`, reverted as a whole if nginx refuses it.
- **Stricter than the CLI for proxies**, because anyone who can commit controls the file: no `--force`, so Cipi's own loopback ports (MariaDB, PostgreSQL, Valkey, SSH, Meilisearch, nginx, another app's Octane/Reverb) are always refused. Link-local and `0.0.0.0/8` upstreams, cloud metadata included, are refused too, and resolved hostnames are checked as well as literal IPs.
- **`node:`** (Node apps): `framework`, `mode`, `version`, `build`, `start`, `output`, `health_path`, with the same presets and validation as `cipi app create --node`. **It is applied by the deploy itself, not by `cipi yml apply`.** Right after the checkout, the recipe's `node:config` runs `cipi yml node-sync <app> <release>` (root). That command reads the section from *that release*, updates apps.json, the build script, the blue/green state and `~/.deployer/node.json`, and the recipe re-reads them. The commit that changes the build or start command is therefore built and started with it.
  - A mode or output change moves nginx only after `current` has moved (`node:finalize`), so nginx never serves a build that does not exist yet. Going from `ssr` to `spa`/`static` retires the slots; going to `ssr` allocates the ports before the switch.
  - A Node major that is not installed fails the deploy before the build: installing runtimes stays with root (`cipi node install`).
  - An invalid file leaves the server's settings in place, and the usual `yml_fail` alert follows from the post-deploy apply.
  - Only with `cipi yml auto <app> on`, which is also what writes the sudo rule for `node-sync`: without it the recipe does not even try. `cipi yml plan` lists the changes the next deploy will make. `node:` on a Laravel app blocks the plan.
- **`search: true | false`** — Meilisearch for Laravel Scout, the same as `cipi search enable|disable <app>`: a key scoped to `<app>-*` and the `SCOUT_*` / `MEILISEARCH_*` variables in `.env`. Installing the engine stays with root: the plan is blocked until `cipi search install` has run and Meilisearch is up. `false` never drops indexes, which only root can purge (`--purge-indexes`). Refused on custom apps.
- **`deploy:` recipe options** — the same set as `cipi app deploy-config`, from the repository: `keep_releases` (1–20), the artisan hooks (`migrate`, `optimize`, `storage_link`, `queue_restart`, `horizon_terminate`), `extra_artisan` (validated, `tinker` refused) and `snapshot` (the pre-deploy database snapshot). Only declared keys are reconciled; a change regenerates `deploy.php` once. Refused on custom apps (no recipe); on Node apps only `keep_releases` and `snapshot` apply — the artisan hooks block the plan.
- **`app.limits`** — `memory_limit`, `fpm_max_children`, `octane_workers`, `worker_procs`, the same as `cipi app limits` and reapplied through it (FPM pool, Octane and worker programs regenerated). The bounds are the CLI's, but a value outside them **blocks the plan instead of being clamped**: nobody is watching an unattended apply.
- **`ssl.force_https: true`** — the HTTP → HTTPS redirect, the same as `cipi ssl force`. The plan is blocked until the certificate exists (`cipi ssl install` stays with root). It can only ever be turned **on** from the file: no cipi command disables the redirect, so `false` against an app already forced is refused rather than silently ignored.
- **`env.required`** — names (never values) the app's `.env` must carry. A missing or empty variable blocks the plan, so code that expects `STRIPE_KEY` is never deployed against a server that does not have it. Purely a gate: nothing is written.
- **`crons:`** — scheduled commands through the same allowlisted runners as `deploy.post` (`artisan`, `npm`, `composer`, `php`, `node`, …; no shell, no pipes, `%` impossible by charset), with `every: 30m` or five cron fields, the same grammar as backup profiles. The declared list replaces only the crontab lines the file manages (tagged `# cipi-yml`); the rest of the app user's crontab — the Laravel scheduler line included — is never touched. `artisan` entries on a non-Laravel app block the plan.
- `cipi yml generate` and `cipi yml example` cover the new keys.
- `lib/routes.sh`: validation moved into `_routes_build_app_redirect`, `_routes_build_redirect` and `_routes_build_proxy`, shared by the CLI and `cipi.yml`. CLI behaviour is unchanged.

### Fixed

- **Old backups were never deleted** (e.g. a `1w` profile still holding archives from August). Three causes, all fixed:
  - **The pre-5.1 layout was orphaned.** 5.1.0 turned the nightly job into the `default` profile (`s3://<bucket>/cipi/default/<ts>/`) and removed the old `cipi backup prune --weeks=N` line. That line was the only thing pruning `s3://<bucket>/cipi/<app>/<ts>/`, so every archive written before the upgrade stayed forever. The same happened to the archives of a removed profile, and to the database dumps in `/var/log/cipi/backups/`, where `cipi deploy --snapshot` still writes pre-deploy snapshots.
    - Every backup run, and `cipi backup prune`, now also prunes those orphans (local and S3). They are kept as long as the **longest** age-based retention of any profile, so nothing goes sooner than a current profile would keep it. With count-only retention (`keep: N`) there is no age to go by, and orphans are left alone. `--dry-run` lists them.
  - **S3 errors were swallowed.** Retention listed S3 with `2>/dev/null`: a denied `ListBucket`, a wrong endpoint or a missing CLI made it prune nothing, every night, with no sign. An empty prefix is still not an error. Any other listing or delete failure is now logged, sends a "Cipi backup retention failed" alert (`backup_fail`) without failing the backup itself, and makes `cipi backup prune` exit 1 with the reason.
  - **Cron PATH.** Root's crontab has no `/usr/local/bin`, where the AWS CLI installs; `lib/backup.sh` now adds it.
- **"Cipi API updated" was sent every night** by the 04:30 soft update, even when Composer changed nothing. `cipi api update` now compares a fingerprint of the locked packages (name, version, dist/source reference) before and after. Only a real change is logged (`API UPDATED: cipi/api A → B`) and notified, with the old and new `cipi/api` versions. Otherwise it prints "already up to date".
- `cipi yml example` printed `every:: command not found` (an escaped backtick in the template).
- `cipi.yml` on a custom app: `workers.queues`, `workers.horizon: true` and `schedule: true` produced artisan workers the app cannot run, or stopped the apply halfway. They now block the plan, like `workers.reverb` and `search` already did.
- `_basicauth_set_user` removed users with a regex, so a user named `a.b` also removed `axb`. It now matches the name exactly, and the temporary file is no longer created world-readable.

### Migration

`lib/migrations/5.4.0.sh`: installs `cipi-deploy-audit`, adds the sudoers rule per app (validated with `visudo`, restored if rejected), appends the audit hooks to each `deploy.php` without touching the rest of the file, switches the trigger cron from `rm` to `mv`, and writes the audit start marker.

**Node 20 → 22.** Node 20 reached end of life in April 2026.
- **Fresh installs:** `setup.sh` now installs Node 22 from NodeSource.
- **Existing servers whose Node is still 20** (the NodeSource package, or a `cipi node default 20`): the migration switches them to Node 22 with `cipi node default 22`, which downloads and verifies the official build and links it into `/usr/local/bin` ahead of `/usr/bin`. The NodeSource package is not touched, so `cipi node default system` restores 20. Laravel asset builds, `cipi app run npm` and `deploy.post` use 22 from their next run.
- **Servers already on another major**, or with no Node at all, are left as they are.
- **Failed download:** the server stays on 20, the migration says how to retry (`cipi node default 22`) and the update carries on.
- A `node_default` notification is sent.

Nothing is deployed, reloaded or restarted.

---

## [5.3.1] — 2026-09-17

### Added — Compliance evidence (`cipi compliance`)

Cipi cannot be ISO 27001 or SOC 2 certified: there is no organisation or service to audit, only software on your server. What a team under audit needs is evidence that the deploy platform meets the controls, in a form the auditor accepts. `cipi compliance` collects that evidence. It is **read-only**: no check changes the server, runs `apt update`, or writes config.

- **`cipi compliance [check] [--days=90] [--json]`** — runs 17 controls and prints pass / warn / fail / info / n/a. Exits 1 on any fail, so it can gate CI or cron.
- **`cipi compliance report [--days=90] [--out=/abs/path] [--no-archive] [--json]`** — writes `/var/log/cipi/compliance/<host>-<UTC time>/` with `report.md` (for the auditor), `report.json`, `evidence/<control>/…` (the raw command output behind each finding) and `SHA256SUMS`, plus a `.tar.gz` and its `.sha256`. Everything is root-only (700/600). The command prints the archive SHA-256 so you can record it outside the server. The run is logged to `cipi.log`.
- **`cipi compliance list`** / **`cipi compliance controls`** — past reports with their counts, and the control catalog with its mapping.
- **Controls and mapping** (ISO/IEC 27001:2022 Annex A · SOC 2 TSC): `ssh` (effective `sshd -T`), `firewall` (ufw default deny), `intrusion` (fail2ban jails, CrowdSec), `patching` (unattended-upgrades, pending security updates from the cached lists, reboot-required), `kernel` (CIS network sysctls), `tls` (`nginx -T` protocols, HSTS, Let's Encrypt expiry and key type), `accounts` (UID 0, empty passwords, accounts not managed by Cipi, sudoers), `ssh_keys` (fingerprints; RSA < 3072 and DSA flagged), `api_tokens` (no expiry, expired, unused for the period, `*` ability, IP allowlist `*`), `gui_2fa`, `secrets` (encrypted and root-only config, key file modes), `deploys` (deploy log banners: trigger, branch, release, commit SHA from Deployer's `REVISION`, result, rollbacks), `backups` (schedule freshness, off-site copy, encryption), `logging` (remote forwarding, auth.log history, journald, auditd), `monitoring` (monitor cron, disabled checks, alert delivery, muted triggers), `time` (NTP), `malware` (`cipi scan`).
- **No secrets in the bundle.** Panel SQLite databases are read as their owner with `sqlite3 -readonly` (PHP PDO fallback), using named columns only. Token hashes, password hashes and 2FA secrets are never selected. SSH keys are exported as fingerprints only, and backup credentials are not exported.
- **Honest about gaps.** `secrets` is at best a warn: the vault uses AES-256-CBC without a MAC, so it is not authenticated encryption, and the report says so before an auditor has to ask. `backups` notes that restore tests are not recorded. `deploys` notes that the person who ran a CLI deploy is in `auth.log`, not in the deploy log. Cipi's own design choices appear as notes, not failures: password SFTP login for `cipi-apps` users, and nginx, databases and PHP kept off unattended-upgrades.

### Added — Redirects (`cipi redirect`) and prefix proxies (`cipi proxy`)

Both are rendered by `_create_nginx_vhost` from `apps.json` (`redirect`, `redirects[]`, `proxies[]`), so they survive every vhost regeneration (alias, www, basic auth, PHP switch, `cipi sync import`), and certbot clones them into `:443` like every other location.

- **`cipi redirect set <app> --to=<url> [--301|--302|--307|--308] [--no-path]`** — every name of the app, www host included, redirects in one hop. The path and query are kept by default (`old.com/a?b` → `https://new.com/a?b`). ACME stays public, so the old name's certificate keeps renewing. Refuses a target served by the app itself (loop).
- **`cipi redirect enable|disable <app>`** toggles the saved target; **`unset`** forgets it.
- **`cipi redirect add <app> <from> <to> [--301|--302|--307|--308] [--no-path]`** — path redirects. `<to>` is a same-app `/path` or an `http(s)://` URL. A `<from>` ending in `/` is a prefix: the rest of the raw request URI is appended (`/blog/x?y` → `https://blog.example.com/x?y`), and `/blog` without the slash goes to the target too; `--no-path` sends everything to `<to>` as is. Otherwise `<from>` is exact and only the query string is carried over (unless `<to>` has its own). Adding an existing `<from>` updates it. **`remove`**, **`list [--json]`**.
- **`cipi proxy add <app> <prefix> <http(s)://upstream> [--strip-prefix] [--preserve-host] [--timeout=60] [--no-buffering] [--force]`** — `location ^~ <prefix>` with `proxy_pass`. Without `--strip-prefix` the URI goes upstream unchanged; with it, `/api/users` → `<upstream>/users` and `X-Forwarded-Prefix` is sent. An upstream with a path (`http://h/v1`) always replaces the prefix, so it requires `--strip-prefix`. WebSocket upgrade, `X-Real-IP`, `X-Forwarded-For/-Proto/-Host`, `proxy_ssl_server_name` for HTTPS upstreams. `Host` is the upstream's unless `--preserve-host`. `--no-buffering` is for SSE, long polling and streamed downloads. Basic auth, when on, covers the prefix. **`remove`**, **`list [--json]`**.
- **Path redirects and proxies keep working while the app redirect is on** — they are more specific than `location /`, so a moved site can keep `/api/` where it was.
- **Validation.** Paths and URLs are limited to a charset with no quotes, `$`, `;`, braces or whitespace, so a rule cannot inject nginx directives. Source paths must be written decoded (nginx matches the decoded URI). Refused: `/`, the ACME challenge, `/favicon.ico`, `/robots.txt`, `/index.php`, `/cipi/webhook`, Reverb's `/app` and `/apps` on a Reverb app, and any path another redirect or proxy already occupies (e.g. a redirect and a proxy on `/api/`). Redirects that would loop back into themselves are refused.
- **Loopback guard.** A proxy to `127.0.0.1`/`localhost` on a port Cipi already uses — nginx itself (80/443), SSH, MariaDB, PostgreSQL, Valkey, Meilisearch, another app's Octane or Reverb — is refused without `--force`. An upstream hostname that does not resolve is refused (nginx resolves it at reload); one that does not answer within 5s is only a warning.
- **Safe apply.** `nginx -t` must pass before the change. If nginx refuses the new vhost, `apps.json` and the vhost are restored and the command exits 1.
- `cipi app show` lists the app redirect, path redirects and proxy prefixes. Two notification triggers: `redirect_change`, `proxy_change` (on by default). Shell completion and `cipi help redirect|proxy`.

CLI only for now: the panel API sudoers are unchanged.

No migration: nothing is installed, scheduled or enabled.

---

## [5.3.0] — 2026-09-11

### Added — Cloudflare Zero Trust (`cipi zt`)

Opt-in, same contract as CrowdSec: **off until you ask**. `setup.sh` / `cipi self-update` never install `cloudflared` and never call `cipi zt enable`. Fail2ban and UFW stay; this feature teaches them about Cloudflare rather than replacing them.

- **`cipi zt token set --token= --account=`** — API token saved root-only at `/etc/cipi/zt.token`. Needs Account.Cloudflare Tunnel (Edit), Account.Access: Apps and Policies (Edit), Zone.DNS (Edit). Origin CA also needs Zone.SSL and Certificates (Edit). This is **not** `/etc/cipi/cloudflare.ini` (certbot DNS-01, Zone.DNS only).
- **`cipi zt enable`** — official `cloudflared` package, locally-managed tunnel, systemd unit, nginx `real_ip` from `https://api.cloudflare.com/client/v4/ips` (`CF-Connecting-IP`), fail2ban `ignoreip` backup of those ranges, CrowdSec allowlist of the same ranges when CrowdSec is already on, cron `cipi zt refresh`. **Does not close 22/80/443.**
- **`cipi zt hostname add <app|--gui>`** — CNAME to `{tunnel-id}.cfargotunnel.com`, ingress `http://127.0.0.1:80`. Public (CDN/WAF, no Access). `cipi app create` does not add this on its own; `status` lists apps not on the tunnel.
- **`cipi zt access enable <app|--gui>`** — Cloudflare Access in front of that hostname. Any authenticated user (tighten the IdP in the dashboard). If the app has a Git webhook, a Bypass application is created for `/cipi/webhook` so GitHub/GitLab/Bitbucket are not 403'd.
- **`cipi zt ssh enable --hostname=`** — ingress `ssh://127.0.0.1:22` plus an Access SSH app. Prints the `~/.ssh/config` `ProxyCommand cloudflared access ssh` block. **Port 22 stays open.** Deployer still SSHs to localhost.
- **`cipi zt lock http [--yes]`** — refuses while any app still renews Let's Encrypt over HTTP-01 (Let's Encrypt does not come from Cloudflare IPs). Then: if every HTTP hostname is on the tunnel, close 80/443 entirely (origin dark); otherwise allow 80/443 only from Cloudflare ranges. `--force` skips the HTTP-01 check.
- **`cipi zt lock ssh [--yes]`** — closes port 22 only if `cloudflared` is active **and** the tunnel already has SSH ingress. Otherwise it would lock you out. Rescue: `cipi zt ssh unlock`. CrowdSec rescue, if enabled, stays reachable.
- **`cipi zt origin-cert <app>`** — Cloudflare Origin CA (optional, 15 years). Replaces `ssl_certificate` paths when a `:443` block already exists. Marks the app so `cipi ssl install` HTTP-01 will not overwrite it. Not a default replacement for Let's Encrypt: Full (Strict) still needs *an* origin cert; the tunnel talks HTTP to `:80` and does not need one.
- **`cipi zt status` / `disable` / `refresh` / `unlock http`**. `disable` restores UFW 22/80/443, removes cloudflared and the tunnel, leaves Let's Encrypt alone.
- Panel sudoers: **`cipi zt status` only**. enable/lock stay with the operator on the CLI.
- **`cipi ssl install` HTTP-01** refuses while `lock http` is on, and while the app has Origin CA. Apps on the tunnel get certbot `--no-redirect` so origin HTTP→HTTPS does not break `cloudflared`. `cipi ssl force` refuses on a tunneled app for the same reason.
- CrowdSec's reverse-proxy check still refuses without `real_ip`; the error now points at `cipi zt enable`. After enable, `_crowdsec_nginx_has_real_ip` sees `/etc/nginx/conf.d/cipi-cloudflare-realip.conf`.

Public sites stay public (no SASE login). Staging, the GUI, and SSH take Access. Visitors of an e-commerce shop go through Cloudflare's CDN/WAF via the same tunnel, not Cloudflare One.

### Added — System monitor (`cipi monitor`)

Dashboards are only useful when someone looks at them; what actually matters is a message when something breaks. `cipi health` watches app URLs — **`cipi monitor` watches the server itself**, from cron, every 5 minutes (`/etc/cron.d/cipi-monitor` + `/usr/local/bin/cipi-monitor`). No metrics storage, no graphs, no agents: state files under `/var/log/cipi/monitor/` and a notification when it matters.

- **Seven checks, all on by default, each toggleable.** `disk` (per-filesystem, warn ≥80% / crit ≥90%), `ssl` (Let's Encrypt expiry ≤14 days), `services` (every installed Cipi service via systemd — nginx, MariaDB, PHP-FPM, Valkey, supervisor, fail2ban, and the conditional ones), `workers` (every configured `*-worker-*` / `*-horizon` supervisor program must be RUNNING), `http_5xx` (5xx in the bytes appended to each app's nginx access log since the previous run — ≥20 **and** ≥5% of requests; per-log byte offsets survive logrotate, first run only baselines), `fs` (`/etc/cipi` or `/var/log/cipi` gone read-only), `load` (1-minute load > 4× cores for 2 consecutive runs — a single spike is noise).
- **Edge-triggered alerts.** ok→fail fires once, warn↔crit escalations fire once, fail→ok sends a recovery (`monitor_ok` trigger), and a persisting failure re-alerts every `reminder_minutes` (default 240, `cipi monitor set reminder --minutes=`). The 5-minute cron never spams.
- **CLI.** `cipi monitor [--json]` runs everything now and exits 1 on warn/crit (scriptable). `cipi monitor list` shows checks, thresholds, current state and last alert. `cipi monitor enable|disable <check>`, `cipi monitor set disk --warn= --crit=`, `set ssl --days=`, `set http_5xx --count= --ratio=`, `set load --factor= --runs=`. `cipi monitor test` sends a sample alert through every delivery path.
- **Triggers.** Each check maps to a notification trigger (`monitor_disk`, `monitor_ssl`, `monitor_services`, `monitor_workers`, `monitor_http_5xx`, `monitor_fs`, `monitor_load`, `monitor_ok`) — mute any of them with `cipi notifications disable <trigger>` like everything else.

### Added — Alert channels: Slack, Discord, Telegram, ntfy, webhooks

Email was the only way out of `cipi_notify()`. It now **fans out to chat channels too**, so every existing trigger — deploys, backups, scans, SSH logins, healthchecks, and the new monitor alerts — reaches Slack/Discord/Telegram/ntfy/a custom webhook with zero changes at the call sites.

- **`cipi notifications channel add <slack|discord|ntfy|telegram|webhook> <id> --url=`** — channels live encrypted in `/etc/cipi/alerts.json`. `list` masks the secret part of webhook URLs and bot tokens; `remove`, `enable`, `disable`, `test <id|all>` round out the management.
- **Telegram** uses the Bot API directly: `channel add telegram <id> --token=<bot-token> --chat-id=<id>` (token from @BotFather; send `/start` to the bot and read `getUpdates` for the chat id). Plain-text messages, truncated at Telegram's 4096-char cap.
- **ntfy** gets `Title`/`Priority`/`Tags` headers; urgent triggers (security events, failures, monitor crits) bump a default-priority channel to `high` automatically. **Slack/Discord** get a formatted text payload (Discord truncated at its 2000-char cap). **webhook** receives structured JSON `{server, trigger, subject, body, ts}` for anything else.
- **Best-effort, never blocking.** Delivery has a 5-second timeout per channel and failures are only logged to `events.log` — a slow webhook can never stall a deploy or a cron run.
- Nothing changes until you add a channel: no channel configured = email-only, exactly as before. The 5.3.0 migration installs the monitor cron and default configs but configures no channels and touches no triggers.

### Fixed — `false` read back as `true` (jq `// true`)

jq's `//` operator treats `false` the same as "absent", so every `// true` default silently re-enabled an explicitly disabled flag. Three of them were live:

- **`cipi notifications disable <trigger>` kept firing.** The trigger was written as `false` to `notifications.json` but read back as enabled, so a muted trigger kept sending email. `cipi notifications list` also showed the wrong state.
- **`cipi smtp configure --tls=off` was ignored.** `tls: false` was stored correctly, then read back as `true` when generating `/etc/msmtprc` — msmtp always got `tls on`, which breaks a plain relay. `cipi smtp status` and `--json` reported the wrong value for the same reason.
- **`health: {enabled: false}` in `cipi.yml` did nothing.** The block was read as enabled, so the healthcheck was never removed and the project file then demanded a `health.url`.

All three now use `!= false` (or `has()`), so an explicit `false` stays false and an absent key still defaults to on. `tests/verify-5.3.0.sh` fails if the `// true` idiom comes back on a boolean flag.

---

## [5.2.3] — 2026-09-10

### Added — Git forges beyond GitHub and GitLab

- **Origin, CodeCommit, Bitbucket, Azure DevOps.** `cipi git` detects [Cursor Origin](https://cursor.com/origin) (`origin.cursor.com`), [AWS CodeCommit](https://aws.amazon.com/codecommit/) (`git-codecommit.*.amazonaws.com`), [Bitbucket Cloud](https://bitbucket.org), and [Azure DevOps](https://azure.microsoft.com/products/devops) (`dev.azure.com` / `ssh.dev.azure.com` / `*.visualstudio.com`) the same way it already does GitHub and GitLab. Save credentials, create the app with an SSH clone URL, and Cipi registers the deploy key (and the webhook, when the forge has one). `cipi git refresh` covers every provider.
- **Tokens.** `cipi git origin-token`, `bitbucket-token`, `azure-token`, `codecommit-token <access-key> <secret-key> <iam-user>`. Matching `remove-*` commands. Bearer for Origin and Bitbucket (or `email:token` Basic for Bitbucket). Azure PAT as Basic empty-user. CodeCommit uses IAM `UploadSSHPublicKey` via curl `--aws-sigv4` (IAM accepts RSA, not ed25519, so Cipi mints a 4096-bit `id_rsa` beside the usual deploy key) and writes `~/.ssh/config` so the SSH Key ID is the username (`Host git-codecommit.*.amazonaws.com`). IAM allows five SSH keys per user.
- **Webhooks.** Bitbucket Cloud: `repo:push` + HMAC `secret` (same token `cipi/agent` already verifies). Azure DevOps: service hook `git.push` with `X-Gitlab-Token` so the existing GitLab header check accepts it. Origin Apps have a single Ed25519-signed webhook, not a per-repo HMAC URL — skipped, deploy with `cipi deploy`. CodeCommit has no HTTP webhook (SNS/EventBridge only) — same.
- **Known hosts.** New apps keyscan `bitbucket.org`, `origin.cursor.com`, `ssh.dev.azure.com`, and the host of the repository URL, not only `github.com` / `gitlab.com`.
- **CrowdSec.** Bitbucket Cloud webhook egress CIDRs from `ip-ranges.atlassian.com` (product `bitbucket`, direction `egress`), fail-open like GitHub's `api.github.com/meta`. Azure / Origin webhook IPs are not a small published list — `cipi crowdsec allow` if a delivery is banned.
- **IDs in `apps.json`.** Bitbucket hook UUIDs and Azure / Origin / CodeCommit string IDs are stored as strings. Numeric GitHub/GitLab IDs stay numbers.

### Added — manual stack upgrades (nginx, MariaDB, PostgreSQL, Valkey)

- **These four stay off `unattended-upgrades` on purpose** — a MariaDB restart is not a 4am surprise. PHP already has `cipi php upgrade` (Sunday 03:30). There is now an operator-facing equivalent for the rest of the blacklisted stack, still **manual, still patch-level only**:
  - **`cipi nginx upgrade [--yes]`** — `apt --only-upgrade` of installed `nginx*` from the nginx.org mainline repo Cipi already configured, `nginx -t`, then reload. `/etc/nginx/nginx.conf` is kept (`--force-confold`); this is not the HTTP/2-bomb rewrite.
  - **`cipi db upgrade [mariadb|pgsql] [--yes]`** — same for MariaDB / PostgreSQL. No engine argument upgrades every installed engine. The prompt says there will be brief downtime.
  - **`cipi service upgrade [nginx|mariadb|postgresql|valkey] [--yes]`** — the generic entry, and the home for Valkey. No name lists installed versions against the current apt candidate. **`all` is refused** (that is what the blacklist exists to prevent). `php` is pointed at `cipi php upgrade`.
- **Shared helper `lib/stack-upgrade.sh`.** Scoped package patterns (`^nginx(-|$)`, `^mariadb-`, `^postgresql`, `^valkey`) so a loose match cannot drag PHP in. Re-asserts the nginx.org / MariaDB.org repos if they were wiped. Lock file `/run/cipi-stack-upgrade.lock`. Mail on success: `nginx_upgrade`, `mariadb_upgrade`, `pgsql_upgrade`, `valkey_upgrade`.
- **Not on a cron, not on the panel.** `setup.sh` / `self-update` do not run these. `/etc/sudoers.d/cipi-api` does not grant them — same rule as `cipi package install`.

### Fixed — `cipi.yml` was a public URL on custom apps

- **A custom app's `cipi.yml` was downloadable.** Custom apps serve `htdocs/` (or a subdirectory) as the nginx document root, so a committed `cipi.yml` answered at `https://domain/cipi.yml`. Every app vhost now denies `/cipi.yml` and `/cipi.yaml` at any path — Laravel included, in case the file is copied into `public/`. Existing servers get the location on update, without regenerating the vhost (certbot's `:443` block is left alone). `cipi yml` also looks for the file in `htdocs/`, which is where a custom app's repository actually lives.

### Added — `deploy.post` in `cipi.yml`

- **`deploy.post` — post-deploy steps that travel with the code.** After every successful deploy, Cipi can run a declared list of allowlisted commands from the live release directory — on both **`cipi deploy`** and the **Git webhook**. Unlike aliases, workers and the rest of the file, this section does **not** require `cipi yml auto <app> on`: commit `deploy.post` in the repository and the steps run as soon as the release is live.
- **Syntax.** Plain strings or structured maps; see `cipi yml example <app>` for a commented template:

  ```yaml
  deploy:
    post:
      - artisan cache:clear
      - artisan scout:import --force
      - npm run build
      - composer dump-autoload -o
      - php scripts/post-deploy.php
      - node scripts/warm-cache.mjs
    # post_on_failure: abort   # default warn
  ```

  Structured form (same allowlist, useful for explicit arguments):

  ```yaml
  deploy:
    post:
      - run: artisan
        command: scout:import
        args: [--force]
      - run: npm
        args: [run, build]
      - artisan: view:cache
  ```

- **Allowlisted runners only** — no free shell. Supported: **`artisan`** (`cache:clear`, `migrate --force`, …), **`npm` / `npx` / `yarn` / `pnpm`** (`run build`, `ci`, …), **`composer`** (`dump-autoload -o`, …), **`php` / `node`** (one relative script path under the release, e.g. `scripts/warm.mjs`). Rejected: unknown runners, `bash`, pipes, `;`, `..` in paths, `artisan tinker`, and other interactive subcommands (same spirit as `cipi app run`).
- **When it runs** — after Deployer finishes (migrate, symlink, worker restart, …), then optional **`cipi yml apply`** (only if auto-apply is on), then **`deploy.post`**, then the **post-deploy healthcheck**, then the success notification.
- **`deploy.post_on_failure: warn|abort`.** Default **`warn`**: log + email (`yml_post_fail`), release stays live. **`abort`**: post-deploy exits non-zero and **`cipi deploy`** fails too — for CI when e.g. `npm run build` must pass.
- **`cipi yml post-deploy <app>`** — run the declared steps now against `current/` (for testing). **`cipi yml plan`** lists them under **After deploy** (informational; they are not server state to reconcile).

## [5.2.2] — 2026-09-09

Two opt-in additions: Meilisearch for Laravel Scout, and an allowlisted `cipi package` for the host binaries a project sometimes needs. Neither is in the default stack, neither is installed by `setup.sh` or `cipi self-update`, and nothing on an existing server changes until someone asks for it.

### Added — `cipi package`

- **`cipi package list | install <name> | remove <name>`.** Installs host tools a Laravel project may need — image optimisers, ffmpeg, the ImageMagick CLI, `pdftotext` — from Ubuntu's own repositories. **The allowlist is the feature**: without it the command is a root apt shell with extra steps. The catalog is closed and every entry has to earn its place — a *stateless binary from an Ubuntu repo* (no daemon, no port, no credentials, no state outliving the process) with a real Laravel package behind it. Anything failing that is not a package but a service, and belongs to `cipi search`, `cipi db install` or the container branch. This is the same rule that put Meilisearch on the other side of the line, written down once.
  - `image-optimizers` → `jpegoptim optipng pngquant gifsicle webp`, exactly the set `spatie/laravel-image-optimizer` documents.
  - `ffmpeg` → `pbmedia/laravel-ffmpeg`. The install prints the warning that matters: run it from a queue worker, never from a web request — the FPM pool is `request_terminate_timeout = 300` and one ffmpeg will take every core on a box shared with MariaDB.
  - `imagemagick` → the `convert`/`magick` CLI. **This is genuinely missing today:** `php8.5-imagick` depends on `libmagickcore`/`libmagickwand` and, through them, on `imagemagick-6-common` (config files only). The binaries live in `imagemagick-6.q16`, which nothing in the chain pulls — so PHP-side Imagick works while `exec('convert …')` does not.
  - `poppler-utils` → `pdftotext`, for `spatie/pdf-to-text` and for feeding PDF content to the Scout indexes above.
  - A single package inside a group is accepted as a name of its own, so `cipi package install webp` works alongside `install image-optimizers`.
- **`install` shows what apt intends to do before doing it** — package count and disk delta, read from `apt-get install -s` on the machine rather than from a number hardcoded here — then asks. Afterwards it verifies each expected binary is on `PATH` and names any that is not, instead of letting the application discover it.
- **`remove` purges only the packages actually present** (naming an absent one turns a no-op into an apt failure), then previews the orphaned dependencies `autoremove` would take and asks before running it — server-wide autoremove on a box that also runs MariaDB and PHP is not something to do silently.
- **Two notification triggers** under a new **Packages** category: `package_install`, `package_remove`. The panel sudoers file allows `package list` only: installing packages as root stays with the operator on the CLI.

### Notes — `cipi package`

- **Chromium is deliberately not in the allowlist, and the refusal says why.** On Ubuntu 24.04 there is no `chromium` deb at all, and `chromium-browser` is a 48 kB transitional package whose dependencies are `debconf` and **`snapd` — "Daemon and tooling that enable snap packages"**. Installing it would add a daemon and a snap that updates itself outside apt's control, which is precisely what this command exists not to do. For `spatie/browsershot`, use Puppeteer's own Chromium (Node 20 is already installed) or Google's apt repository — both deliberate choices, not a side effect of an allowlist entry.
- **Ghostscript and `fonts-dejavu-core` are already installed** and are not in the list: they arrive as *Recommends* of `php-imagick`, and `setup.sh` passes no `--no-install-recommends`.
- **PDF through ImageMagick will still fail after installing it**, and not for a missing package: `imagemagick-6-common` ships `/etc/ImageMagick-6/policy.xml` with the PDF/PS/EPS coders disabled (the Ghostscript CVEs). That file exists on every Cipi server. `pdftotext` is not affected by the policy, which is part of why `poppler-utils` earned a place.

### Added — `cipi search`

- **`cipi search`** — a self-hosted search engine for Scout, wired the way the rest of Cipi is: **native, not a container**. Meilisearch is a single static Rust binary with no runtime dependencies, so it installs as a binary, a config file and a systemd unit alongside Nginx/PHP-FPM/MariaDB/Valkey. Engines that need a runtime around them (Elasticsearch, Typesense, Qdrant) belong in the container branch; this one does not, and that is the line. For a Laravel app it is `cipi search enable <app>` plus a `scout:import` — no Algolia account, no per-record billing.
  - **`cipi search install [--version=] [--port=] [--force]`.** Downloads the release binary for this architecture from GitHub (amd64/aarch64), creates the `meilisearch` system user, `/var/lib/meilisearch` (0750), `/etc/meilisearch.toml` and a hardened unit, then waits on `GET /health` before claiming success. Listens on **127.0.0.1** only — never a public address, so there is no firewall hole to open and no TLS to terminate. Meilisearch publishes no checksum beside its binaries, so the download is verified the only way available: it is executed and asked for its version before it is allowed to replace anything.
  - **`cipi search enable <app>`.** Mints an API key scoped to the index pattern `<app>-*` with exactly the actions Scout calls (`search`, `documents.*`, `indexes.*`, `settings.get`, `settings.update`, `tasks.get`, `stats.get` — **not** `keys.*`), then writes `SCOUT_DRIVER`, `SCOUT_PREFIX=<app>-`, `MEILISEARCH_HOST` and `MEILISEARCH_KEY` into `shared/.env`. The previous `SCOUT_DRIVER` is recorded so `disable` can put it back.
  - **`cipi search disable <app> [--purge-indexes]`**, **`list`**, **`status [--check] [--json]`**, **`key show <app>`**.
  - **`cipi search key rotate <app>`** and **`cipi search key rotate --master`**.
  - **`cipi search upgrade [--version=] [--reset-data] [--yes]`** and **`cipi search remove [--keep-data]`**.
- **Isolation is the design, not a note in the docs.** Meilisearch has no databases and no per-tenant separation, so one shared instance needs an explicit boundary. Cipi's is the index prefix, and **Cipi writes it — the operator does not choose it**: two apps that pick the same index name are not separated by a key pattern. It holds because a Cipi app username is `^[a-z][a-z0-9]{2,31}$` with **no hyphens**, so `blog-` can never be a prefix of `blogs-` or the reverse, and every index name belongs to exactly one app. An app that ignores `SCOUT_PREFIX` does not collide with its neighbour — it gets a 403. `enable` still asserts the non-overlap before minting a key.
- **The master key never reaches an app, an argument list, or a config file.** It lives in the vault (`/etc/cipi/search.json`) and in `/etc/cipi/meilisearch.env`, mode **0600 root:root**, read by systemd as root *before* the unit drops to the `meilisearch` user. `--master-key` on an `ExecStart` line would put it in `/proc/<pid>/cmdline`, which every app user on the box can read — the same reason `cipi search`'s own HTTP calls pass the `Authorization` header to curl through a stdin config file instead of `-H`.
- **`cipi app delete` revokes the app's key and drops its indexes.** The engine knows nothing about `apps.json`: without this, deleting an app left a live, working API key behind for a Unix user and a home that no longer exist.
- **`cipi app clone` gives the clone its own key and prefix.** The source's `MEILISEARCH_*` and `SCOUT_PREFIX` are excluded from the copied `.env` for a sharper reason than the Reverb exclusion next to it: the source's key is valid for the *source's* prefix, so a clone that inherited it would not fail — it would reindex straight into production's indexes.
- **Meilisearch appears in `cipi status`, `cipi service list|start|stop|restart` (`meilisearch`, or `search`) and shell completion**, but only where the unit exists.
- **Six notification triggers** under a new **Search** category: `search_install`, `search_enable`, `search_disable`, `search_key_rotate`, `search_upgrade`, `search_remove`.
- **The panel sudoers file** allows `search status|list|enable|disable`. `install`, `upgrade`, `key rotate` and `remove` are deliberately **not** in it: they change or destroy server state and stay with the operator on the CLI.

### Notes

- **Rotating the master key regenerates every API key on the server.** Meilisearch derives a key's value from its uid and the master key, so the uids survive and the values do not. `key rotate --master` therefore rewrites every enabled app's `.env` in the same run — otherwise the whole server loses search at once, silently, at the next master key change. It says which apps it is about to touch before it starts.
- **Upgrades are the real cost of this feature, and the command is built around that.** A Meilisearch store is readable only by the version that wrote it. `cipi search upgrade` asks the new binary which in-place upgrade flag it supports (`--upgrade-db` on current releases, `--experimental-dumpless-upgrade` on older ones) rather than guessing from a version number, applies it through a one-shot systemd drop-in, and then restarts **without** it to prove the unit still comes up on its own. If the engine refuses the store, the old binary is put back and the service restarted — nothing is dropped without an explicit answer. Only if you say so does it delete `data.ms`, reissue every app key (a wiped store has no keys, so every `.env` would otherwise be dead) and print the `scout:import` commands.
- **Meilisearch is not in `cipi backup` and that is deliberate.** A Scout index is derived data; `scout:import` rebuilds it from the database that *is* backed up. Adding it to S3 would mean paying to store a rebuildable artifact whose format is pinned to an engine version.
- **RAM.** `install` refuses below **512MB** MemAvailable (`--force` overrides) and warns below 1GB. Meilisearch memory-maps its LMDB store, so its RSS understates what it asks the kernel for; on a 1GB VPS already running MariaDB tuned to that RAM, an OOM kill is a real outcome and the kernel does not always pick Meilisearch.
- **You may not need it.** For a small dataset Scout's `database` driver — or Postgres full-text, already in the stack since 5.0 — needs no extra service, no extra memory and no upgrade path. `cipi search status` says so on a server where it is not installed.

---

## [5.2.1] — 2026-09-09

Recovery commands: re-sync GitHub/GitLab deploy keys and webhooks, and restore an app home to the permission model Cipi created it with.

### Added

- **`cipi git refresh [app]`.** Walks every app with a GitHub or GitLab repository (or one named app) and re-registers the local SSH deploy key plus the deploy webhook. Stale IDs in `apps.json` are replaced. Remote leftovers titled `cipi:<app>` or pointing at this app's webhook URL are removed first so duplicates are not left behind. Custom/SFTP apps get the key only. A missing or rejected PAT is reported per app (`cipi git github-token` / `gitlab-token` first). **`--rotate-keys`** mints a new ed25519 key and swaps it in `authorized_keys` (Deployer still SSHs to localhost with it). **`--rotate-secret`** mints a new `CIPI_WEBHOOK_TOKEN` in `apps.json` and `shared/.env`. Both ask before touching every app unless **`--force`**. If GitHub refuses the existing pubkey because it is already a deploy key on another repo, refresh generates a new key for that app and continues.
- **`cipi app fix-permissions [app]`.** The panel already had `cipi api fix-permissions` and `cipi gui fix-permissions`; apps did not. A blunt `chown -R app:app /home/<app>` is wrong: nginx writes vhost logs as `www-data` into `logs/` (2775 setgid), the home must stay **750** so `www-data` (in the app group) can read the docroot, `.ssh` must be **700** or OpenSSH StrictModes refuses the deploy key, and `shared/.env` is **640**. This command reapplies that layout — ownership of the tree except `logs/`, then the log/ACL helper, storage dirs **775**, Composer `auth.json` **640**, `cipi-databases.env` **600**. One named app, or every app. **No migration:** `self-update` copies the libs and refreshes shell completion. The panel sudoers file lists the new command so a future GUI can call it; existing servers pick that line up the next time sudoers is rewritten (the CLI runs as root and does not need it).

### Fixed

- **`self_update` mail on a same-version refresh.** The nightly cron always copies the libs even when `version.md` has not moved. The `self_update` email is now decided from a snapshot taken before `/etc/cipi/version` is rewritten, and is sent only when that snapshot differs from the downloaded version. A refresh that stays on the same release is silent.

### Notes

- Deploy keys and webhooks on GitHub/GitLab do not vanish when a PAT expires — they only become unmanageable via API. Refresh is for the case where they were deleted, the stored IDs drifted, or you just installed a new token and want every app re-attached.
- `cipi deploy` already runs the log-ACL helper before Deployer. `fix-permissions` is the full home, on demand, after someone unpacked a zip as root or chmod'd `.ssh` to 775.

---

## [5.2.0] — 2026-09-08

Opt-in CrowdSec (engine **and** a registered firewall bouncer) and a nightly integrity check. Neither is installed by `setup.sh` or `cipi self-update`. There is no WAF.

### Added

- **`cipi crowdsec enable`.** Installs the engine **and** `crowdsec-firewall-bouncer-nftables` (or `-iptables`) registered with `cscli bouncers add` — decisions without a bouncer ban nothing. Acquisition reads `/home/*/logs/nginx-{access,error}.log`, which is where every Cipi vhost actually logs; `/var/log/nginx` alone holds only the catch-all server block, so the nginx scenarios would never see application traffic. On Ubuntu 24.04 iptables is nft, so the bouncer matches fail2ban's `iptables-multiport`. enable refuses below **512MB** MemAvailable, refuses if nginx looks like a reverse proxy without `set_real_ip_from` + `real_ip_header` (would ban Cloudflare, not the attacker), and allowlists **this SSH session**. `disable` **flushes CrowdSec chains/tables, then purges**, so DROP rules cannot outlive `cscli`.
- **Rescue TLS listener.** enable starts a TLS server on a high port. The TLS handshake runs in the connection's own thread with a deadline, never in `accept()`: wrapping the listening socket lets one peer that opens a connection and sends nothing hold the break-glass path shut for as long as it likes. Concurrent connections are capped below the unit's `TasksMax`. One GET with a one-shot token allowlists the TCP peer (never `X-Forwarded-For`), unbans that IP in CrowdSec and fail2ban, mails a new token, and dies. Not a login, not an SSH key. UFW opens the port; an ACCEPT is punched at the head of the CrowdSec chain (and again on every bouncer restart) so a DROP-all ban cannot close it. `cipi crowdsec rescue token|rotate`. `status` shows the port and cert fingerprint, not the token.
- **Allowlists.** Localhost, RFC1918, Let's Encrypt HTTP-01. GitHub webhook CIDRs from `api.github.com/meta` **`.hooks`** (fail-open: a dead fetch keeps the previous file). GitLab.com egress CIDRs are hardcoded, dated **2026-09-07**, and documented as rotting.
- **`cipi ban list|unban`** includes CrowdSec when the engine is up.
- **`cipi scan`.** Nightly (04:40): **integrity** of `current/` (or `htdocs/`) against a sha256 manifest written at every successful deploy **and rollback**, then **one** ClamAV process on **upload dirs only** with rfxn PHP-webshell signatures. Manifests live in `/var/lib/cipi/manifests` as **root:root 0600**, never in the app home: `open_basedir` gives PHP all of `/home/<app>/`, so a manifest kept there is editable by the very webshell the check exists to catch. The webhook deploy runs as the app user and reaches the writer through one sudo entry pinned to its own app name, and **every re-baseline is written to `events.log`** — a manifest rewrite with no deploy beside it is the thing to look for. Comparison slices sha256sum records by offset instead of splitting on whitespace: names with spaces were truncated in the report, and GNU coreutils escapes records holding a backslash or a newline, which a hash-anchored filter dropped entirely (a webshell called `sh\ell.php` was invisible). Timeouts, failed signature updates and releases that could not be hashed in full mail **`scan_incomplete`** — not "clean". Extra/changed files mail **`scan_integrity`**. FPM `open_basedir` / pool-user drift is included in that mail. Isolation itself (per-app Unix user + `open_basedir`) was already Cipi; this only checks it is still there. `enable` refuses below **2GB** MemAvailable or 3GB free on `/var` (`--force` to override): clamscan loads the whole signature set per run, and an OOM kill at 04:40 may take MariaDB with it.
- **Shell tab-completion, installed automatically.** `setup.sh` and every `cipi self-update` write `/etc/bash_completion.d/cipi`, `/usr/share/zsh/vendor-completions/_cipi` (when that directory exists) and an `/etc/profile.d/cipi-completion.sh` loader that fires for every interactive bash and zsh shell — with or without the `bash-completion` package, which `setup.sh` now also installs. Nobody edits a dotfile; a new login shell has it. `cipi completion bash|zsh` is there only for a non-login shell or a custom rc file (`--print` emits the raw script and changes nothing). It completes the top-level verbs, each verb's sub-commands and flags, and `cipi help <topic>`; app names are filled in from `/etc/cipi/apps-public.json` when the shell's user can read it (a root session, or the `cipi-api` group), and everything else is a static word list that works for any user. `sudo cipi <TAB>` resolves through the stock sudo completion. Hand-written, not framework-generated: `tests/verify-5.2.0.sh` fails if the verb list drifts from the dispatch in `cipi`.
- **Migration 5.2.0.** Installs `cipi-scan-manifest` and the two rescue helpers, creates the manifest store, grants each existing app its manifest sudo entry, and adds `SSH_CLIENT` / `SSH_CONNECTION` to `env_keep` in `/etc/sudoers.d/cipi-sudo`. The helper install is not optional housekeeping: `self-update` never re-execs, so the copy loop running during the upgrade is the *pre-5.2.0* one and knows nothing about the new binaries — without this, `crowdsec enable` refuses to start the rescue listener and no deploy ever refreshes a manifest. `crowdsec enable` allowlists the session it is typed from, and `setup.sh` sets `PermitRootLogin no` — so the normal path is `sudo cipi`, and sudo's `env_reset` was dropping the only variables that carry the operator's IP. The candidate file is validated with `visudo -c` before it replaces the live one. Nothing else is migrated: CrowdSec and the scan stay off.

### Notes

- CrowdSec is 24/7 after enable. The scan is the nightly job.
- `cipi status` lists CrowdSec, its bouncer and the rescue listener only when those units exist. A rescue listener that has stopped is the one thing you want to find before you need it, not after.
- The rescue listener runs as root (redeeming needs it) but with `NoNewPrivileges`, `ProtectHome=read-only`, `PrivateTmp` and a `MemoryHigh` cap. `ProtectSystem` and `SystemCallFilter` are deliberately left off — hardening that can break break-glass is worse than the surface it removes.
- The rescue throttle applies to wrong tokens only. A correct token is always honoured, whatever the peer typed before it.
- `cipi ban list` reads `.decisions[]` out of `cscli decisions list -o json`, which returns *alerts*. Reading `.value` at the top level printed a decision count and then no addresses at all. `cipi ban unban` asks before it claims success, because `cscli decisions delete` exits 0 whether it removed something or nothing.
- The integrity check tells you a tree changed between deploys. An attacker who owns the app user can still re-baseline through the sudo entry, so read `events.log` alongside the alert.
- Pre-symlink checkpoint and inotify on uploads are not this release.

---

## [5.1.3] — 2026-09-07

A hotfix for `cipi ini list`: the table header printed, then the command died on the first setting.

### Fixed

- **`cipi ini list` crashed with `_INI_SOURCE: unbound variable`.** `_ini_effective` recorded which layer a value came from by assigning a global, then the caller captured the value with `val=$(_ini_effective …)`. Command substitution runs in a subshell, so the assignment never reached the parent, and `set -u` killed the process on the first catalog key — after printing the "SETTING / VALUE / SET BY" header and nothing else. The function now sets `_INI_VALUE` and `_INI_SOURCE` in the current shell; `list`, `get` and the companion-limit cascade all read those directly. **No migration:** the next `cipi self-update` copies the new `lib/ini.sh` and that is the whole fix.
- **A regression test now fails if this class of bug returns.** `tests/verify-5.1.3.sh` walks the full catalog under `set -u` and refuses a `$(_ini_effective)` call site.

---

## [5.1.2] — 2026-09-03

WebSockets, done properly. Reverb has been in Cipi since 5.0.0, but only as far as "a port, a Supervisor program and an Nginx proxy" — the parts that decide whether a WebSocket app actually works in production were missing, and one of them was quietly breaking ordinary routes.

### Fixed

- **The Nginx location for Reverb swallowed every URL beginning with `/app`.** It was written as `location /app`, and in Nginx that is a *prefix* match, not a path: `/appointments`, `/apple`, `/application/...` — any route whose path started with those four characters — was proxied into Reverb instead of reaching Laravel, on every app with Reverb enabled. The block is now the regex `~ ^/apps?(/|$)`, which matches only the two paths the Pusher protocol actually uses: `/app/{key}` for the WebSocket handshake and `/apps/{id}/…` for the HTTP API the application broadcasts through. (An app with its own `/app` or `/apps` route still cannot use Reverb behind the same domain — those paths belong to the protocol.)
- **`proxy_read_timeout` was set to exactly Reverb's ping interval.** Both were 60 seconds, and an idle WebSocket sees traffic only when Reverb pings it — so every idle client was a coin flip between the ping and the timeout. The timeout is now well clear of it; Reverb's own ping/prune cycle is what reaps dead connections, which is what it is there for.
- **Disabling Reverb left the app broadcasting into a dead server.** `cipi app reverb disable` removed the Supervisor program and the Nginx block but left `BROADCAST_CONNECTION=reverb` in the `.env`, so every broadcast failed afterwards. Cipi now records what the app was broadcasting through before Reverb took over and puts that back on disable (falling back to `log`).
- **`workers.horizon: false` in `cipi.yml` did nothing.** The plan read the value with jq's `// empty`, and that operator treats `false` exactly like a missing key — so declaring `horizon: false` on an app running Horizon read back as "not declared" and no action was planned, while the mutual-exclusion check simultaneously refused to accept the queue workers declared alongside it. Both `horizon` and the new `reverb` are now read with `has()`.

### Added

- **Reverb credentials are generated.** `REVERB_APP_ID`, `REVERB_APP_KEY` and `REVERB_APP_SECRET` were left for the admin to invent — and an empty set is precisely what stops `reverb:start` from booting. `cipi app reverb enable` now writes a set on first use and never touches it again: rotating a key would disconnect every live client and invalidate any frontend bundle already built against it, so existing values always win (an app that arrived with its own credentials keeps them).
- **`VITE_REVERB_APP_KEY`, `VITE_REVERB_HOST`, `VITE_REVERB_PORT` and `VITE_REVERB_SCHEME`** are written alongside them. Vite reads these at build time and bakes them into the bundle; Cipi's `node_build` step runs after Deployer has linked the shared `.env`, so a deploy now produces a frontend that can actually find the socket.
- **`ws://` or `wss://` is decided from what the server serves, not assumed.** A brand-new app with no certificate gets `http`/80, an app with one gets `https`/443 — and installing a certificate later (HTTP-01 or DNS-01) moves the app's Reverb settings to `wss://` on the spot. Previously the values were hardcoded to `https`/443 at enable time, which meant a browser refusing the connection as mixed content, with nothing in the Reverb log to explain it. A domain change re-derives them too, and a wildcard domain resolves to a concrete host (`www.example.com`) because no browser can open a socket to `*.example.com`.
- **The file-descriptor ceilings a WebSocket server runs into are lifted.** Every open socket costs one descriptor inside Reverb and two connections inside Nginx, and the stock 1024 soft limit stops an app at roughly a thousand concurrent clients — with nothing in any log to say why. Cipi now ships a systemd drop-in raising Supervisor's `LimitNOFILE` to 65535 (and therefore every program it runs, Reverb included), and sets `worker_rlimit_nofile 65535` with `worker_connections 8192` in `nginx.conf`. Supervisor picks its new limit up only on a restart, which also restarts every queue worker on the server — so Cipi says so rather than doing it behind your back; `cipi app reverb enable <app> --restart-supervisor` does it in one go.
  - The drop-in rather than supervisord's own `minfds`: `minfds` makes supervisord **refuse to start** when the limit cannot be reached, which would take every queue worker on the box down with it.
- **`workers.reverb: true|false` in `cipi.yml`.** Reverb was the one Laravel extra that could not be declared in a project file even though Horizon, the queue workers and the scheduler all could. It is planned, applied and emitted by `cipi yml generate` like the rest, and declaring it on a `--custom` app is refused up front.
- **`cipi app reverb status` says what a client should be dialling** — the full `wss://host:port/app/{key}` — and warns when the `.env` is missing a credential, when the app has a certificate but is still configured for `ws://`, and when Supervisor is still running with the old open-file limit.
- **Cloning a Reverb app clones its Reverb.** `cipi app clone` copied the source's `REVERB_*` keys into the new `.env` — pointing the clone's frontend at the production socket and handing it the production app secret — while never starting a Reverb for it. The clone now gets its own port, its own credentials and its own domain, the way it already got its own Octane.

**Migration 5.1.2** applies all of this to servers that are already running: it raises both limits (reporting whether Supervisor still needs a restart), rewrites the Nginx vhost of every app whose Reverb location is still the greedy prefix — backed up to `/var/lib/cipi/vhost-backup-5.1.2`, tested, SSL reapplied, and rolled back as a batch if `nginx -t` fails — and fills in the missing `.env` keys **without overwriting anything already there**, so an app whose socket settings were tuned by hand keeps them.

---

## [5.1.1] — 2026-09-02

A hotfix for 5.1.0: one unterminated heredoc, and wildcard domains made to work end to end.

### Fixed

- **One unterminated heredoc broke app creation, every vhost rewrite, and emptied FPM pools.** `_create_fpm_pool` ended its heredoc with `${overrides}EOF` on a single line. A heredoc only closes on a line holding the delimiter *alone*, so the body ran on: the pool file was truncated to **zero bytes** by the redirection and the run then died on an unbound variable, and the runaway body swallowed the next function, `_nginx_reverb_location_block`, whole. Consequences, all from the same line:
  - `cipi app create` aborted at the PHP-FPM step.
  - Every vhost regeneration — `cipi alias add/remove`, `cipi www`, `cipi basicauth`, `cipi app suspend`, a PHP version change — died with `_nginx_reverb_location_block: command not found` *after* apps.json had been written, so the panel's state and nginx drifted apart.
  - Migration 5.1.0 called `_create_fpm_pool` for every app, so **upgraded servers can be left with empty pools**: the sites keep serving until the next php-fpm restart, then answer 502.

  **Migration 5.1.1** rebuilds every FPM pool (reporting the ones that had been emptied), restarts the affected `php*-fpm` after a config test, and regenerates the vhosts that no longer match apps.json — healthy vhosts are left untouched, backups go to `/var/lib/cipi/vhost-backup-5.1.1`, and a failing `nginx -t` rolls the batch back.
- **A regression test now fails if this class of bug returns.** `tests/verify-5.1.1.sh` sources each library and checks that every function it defines is actually defined afterwards — an unterminated heredoc makes the functions behind it disappear, which is exactly what went unnoticed here.

### Fixed — wildcard domains

- **`*.example.com` was rejected as a primary domain.** `cipi app create` and `cipi app edit --domain=` validated the primary with the non-wildcard matcher, so a multi-tenant app fronted by one wildcard vhost could not be created at all — even though nginx serves a wildcard `server_name` natively and `cipi.yml` documents `*.${domain}` as an alias. Wildcards are now accepted for the primary domain of `app create`, `app edit --domain=` and `app clone --domain=`.
- **Every URL built from the domain was unusable on a wildcard app.** `APP_URL`, the deploy webhook shown by `cipi app show` / `cipi deploy webhook`, and the webhook registered with GitHub or GitLab were all built as `https://*.example.com/…`, which is not a hostname and which both providers refuse. They now name a concrete tenant host (`www.example.com`).
- **SSL could not work on a wildcard app.** Let's Encrypt validates a wildcard over DNS-01 only, and certbot names the lineage after the bare domain — but Cipi passed `--cert-name '*.example.com'` and looked for `/etc/letsencrypt/live/*.example.com`, so nothing matched. Certificate names and lineage lookups now strip the wildcard label everywhere (install, force, renew-time reinstall, domain change, app delete, `cipi domains`).
- **A single wildcard alias failed the whole certificate.** `cipi ssl install` sent every alias to HTTP-01, and one `-d '*.example.com'` fails the entire order — so an app with a wildcard alias could not get a certificate for any of its domains. Wildcard aliases are now left out of the HTTP-01 certificate with a warning pointing at `--dns=cloudflare`, and a wildcard *primary* is refused up front with the two commands that do work.
- **`cipi ssl install --dns=cloudflare --wildcard` doubled the wildcard label** when the primary domain already was one (`*.*.example.com`).
- **`cipi www force-to-root|force-from-root` and `cipi health set` produced nonsense on a wildcard app** — `www.*.example.com` as a server_name, and a healthcheck (with post-deploy rollback attached) aimed at `https://*.example.com/up`. Both now stop with an explanation; `cipi health set` asks for an explicit `--url`.
- **`cipi app create` now says how to secure a wildcard app**, printing the `cipi ssl dns set` / `cipi ssl install --dns=cloudflare` pair in the summary instead of the plain `cipi ssl install` that cannot work there.

---

## [5.1.0] — 2026-09-02

Thanks to **Alberto Peripolli** for putting Cipi through a real multi-tenant SaaS deployment and reporting every one of the problems this release fixes.

### Fixed

- **The "deploy failed" notification never fired.** `_deploy_run` ran Deployer as a plain command under `set -euo pipefail`, so a non-zero exit killed the `cipi` process on the spot: the failure branch, its warnings, the rollback hint and the `deploy_fail` email were unreachable code. The run is now wrapped so the real status is read from `PIPESTATUS[0]`, and both the CLI and the automatic webhook path report success **and** failure by email. `cipi deploy` also exits non-zero when the deploy failed, so CI and webhooks can see it. The same bug and the same fix applied to `cipi deploy --rollback`.
- **Backups silently skipped every database an app created at runtime.** `cipi backup run` dumped exactly one database per app — the one named after the app. A multi-tenant application creating `tenant_1`, `tenant_2`, … appears in no registry, so none of them were ever saved. Databases are now discovered from the engine itself (minus system schemas) and selected with glob patterns.
- **Backups of `--custom` apps failed on every run.** The archive step ran `tar -C /home/<app> shared/`, but a `--custom` app has no `shared/` — its files live in `htdocs/`. Every run errored, marked the backup as failed, and saved nothing for those apps.
- **`cipi worker horizon enable` left Horizon half-enabled.** `reload_supervisor` returns non-zero when `supervisorctl reread/update` complains, which under `set -e` aborted the function *before* `apps.json` was updated — so `enable` printed nothing after "Enabling Horizon…" and `status` still reported `disabled`. The state is now always written, the command reports what supervisor actually did, and `status` surfaces drift between the two.
- **A server-wide php.ini change could not reach any app.** Every FPM pool hardcoded `php_admin_value[upload_max_filesize]`, `post_max_size` and `max_execution_time`, and pool values outrank `conf.d`. Pools now carry only what is genuinely per-app (`open_basedir`, the error log, explicit overrides) and inherit everything else.
- **The CLI SAPI was never configured.** Cipi wrote `99-cipi.ini` for FPM only, so queue workers, `artisan` and cron ran on the PHP package defaults. Both SAPIs are now written, and **migration 5.1.0** backfills the CLI file on existing servers.
- **Deploy logs had no dates and no release numbers.** `/home/<app>/logs/deploy.log` was raw Deployer output appended forever, which made a deploy that failed overnight unreadable afterwards. Every line is now timestamped and each run is bracketed by a banner naming the trigger, the branch, the release and the duration.
- **HTTPS requests matching no app landed on an arbitrary app.** `:80` had a default server but `:443` never did, so a request with an unknown `Host` fell through to whichever vhost nginx loaded first — for a wildcard multi-tenant app, straight into a tenant resolver that cannot parse it.
- **Every backup run aborted before archiving anything** when an app had no `shared/` (or no `htdocs/`) directory. The helper that decides what to archive ended on a conditional, so "nothing to archive" was returned as a *failure* and `set -e` killed the run — before it could even print the "skipped" warning it had for exactly that case.
- **`cipi worker horizon enable` aborted at the first step, not the last.** `_supervisor_remove_program` ended on a conditional too, returning non-zero in the ordinary case where the app's supervisor file still holds other programs — and it is called before Horizon's own program is written. This is the deeper cause of the half-enabled Horizon reported against 5.0.x; the `reload_supervisor` guard added earlier in this release was necessary but not sufficient.
- **`local a="$1" b="…${a}…"` does not work.** Bash expands `${a}` before `local` has assigned it, so under `set -u` the function dies with `a: unbound variable`. Eight of these existed; they survived only because a variable of the same name usually happened to exist in the calling scope. All are now split into separate statements, and the test suite fails if one comes back.
- **Two more helpers returned non-zero on their success path**: the legacy prune reported failure precisely when it *had* deleted something, and `cipi sync export` returned a non-zero exit code after a successful export.
- **A disabled backup profile kept running.** `jq`'s `//` operator treats `false` as absent, so reading `enabled` returned an empty string instead of `"false"` — `cipi backup profile disable` had no effect on the schedule or on `cipi backup run`. Booleans are now read explicitly. The same read made `Encrypted` display as blank.
- **`tar` warnings were treated as backup failures.** `tar` exits 1 for "file changed as we read it", which happens constantly on a live application writing its logs — so a perfectly good archive was reported as failed and sent a `backup_fail` email. Only exit 2 and above now counts as a failure.
- **A truncated archive was stored as if it were a backup.** A dump cut short by a full disk is still a non-empty file, so the existing size check passed it. Every archive is now integrity-checked before it is shipped, and a corrupt one is discarded and reported instead of quietly replacing a good backup.
- **`cipi backup fetch` reported success when it downloaded nothing.** `aws s3 cp --recursive` exits 0 on a prefix that holds no objects, so a mistyped timestamp produced "Backup available at …" pointing at an empty directory.
- **`cipi backup verify` said "passed" after verifying nothing.** With no runs yet it now says so plainly rather than offering a false reassurance.
- **A newly created backup profile was immediately reported as overdue**, including by email, before its first scheduled run could possibly have happened.
- **Migration 5.1.0 could abort and pin a server on the old version.** A `grep` that matched nothing, under `set -o pipefail`, failed the assignment reading the previous retention — and a failed migration makes `cipi self-update` refuse the release and retry, failing again, every night. Every step of the migration now degrades to a warning and carries on.
- **The nginx catch-all reported "already claimed" when it simply could not write its file**, sending anyone debugging it after the wrong vhost.
- **`cipi yml example` produced a template that failed validation.** Its placeholder names sat outside the target app's namespace, so the documented first step (`cipi yml example > cipi.yml`, then validate) failed with four errors. It now takes an optional app name — `cipi yml example <app>` — and writes the template in that app's namespace, valid as-is.
- **`cipi self-update` said only "Download failed".** git's stderr was discarded, so the one message that explains what happened — no DNS, no outbound HTTPS, a missing branch, a full disk, an expired CA bundle — never reached anyone. The real error is now printed, the likely cause is named, and the command to reproduce it by hand is shown. The clone also runs under a 180-second timeout instead of being able to hang indefinitely, and a missing `git` is reported as such.
- **`set +e` blocks re-enabled errexit instead of restoring it.** The deploy helpers turned `set -e` back on unconditionally at the end of a guarded block, which silently changed the shell's contract for whatever called them. Now the previous state is saved and restored, so these functions are safe to call from any context.
- **A failed connection was reported as HTTP status `000000`.** `curl -w '%{http_code}'` already prints `000` when it cannot connect, so the `|| echo "000"` fallback appended a second one — the wrong value reached healthcheck alerts and the state files under `/var/log/cipi/health`.
- **Wildcard domain aliases were rejected.** `cipi alias add <app> '*.example.com'` failed validation even though nginx matches wildcard `server_name` natively and multi-tenant apps need it.

### Added

- **`cipi backup profile` — backup strategies instead of one hardcoded job.** A profile decides scope (`all`, `files`, `db`), which apps and databases it covers, which tables to skip, how often it runs, where it goes (`local`, `s3`, or both) and how long it is kept (`--keep=N` runs, `--keep-days`, `--keep-weeks`). Profiles are independent, so a 30-minute database copy kept locally coexists with an encrypted nightly full copy on S3. Retention is mandatory — a profile that would grow without bound is refused.
- **The backup schedule is managed for you.** `cipi backup configure` and every profile change rewrite a marked block in root's crontab; the pre-5.1 hand-written lines are absorbed on migration. Nothing outside the block is touched.
- **Application files and databases are stored separately** — `apps/<app>/files.tar.gz` next to `databases/<engine>/<db>.sql.gz`, with a manifest per run — so a database-only profile costs nothing to take and a database can be restored without unpacking an app.
- **Client-side backup encryption** (`--encrypt`): AES-256 before anything leaves the server, so the bucket operator never holds readable data. `cipi backup key show` prints the key to store off-server; `cipi backup fetch` downloads and decrypts a run for restore.
- **`cipi backup verify`** checks the newest run of each profile actually decompresses (`--deep` downloads from S3 to do it), and **`cipi backup status`** shows destinations, profiles and last results. An hourly watchdog raises `backup_stale` when a profile has not succeeded within twice its own interval.
- **`cipi ini` — guided php.ini editing.** `cipi ini list` shows the effective value of every tunable setting and which layer set it; `cipi ini set upload_max_filesize=50M` applies it server-wide to **both** FPM and CLI; `--app=<app>` scopes it to one app. `post_max_size` and `memory_limit` are raised along with an upload limit that would otherwise cap it, and nginx's `client_max_body_size` is flagged when it would. Settable keys are an explicit whitelist; `open_basedir`, `auto_prepend_file`, `extension` and friends are refused by name with the reason.
- **`cipi yml` — optional per-project `cipi.yml`.** An app can carry a file in its repository declaring domain aliases, PHP version and settings, **extra databases**, **queue workers**, its **healthcheck** (URL, expected status, grace period, whether to check after a deploy and whether to roll an unhealthy release back) and its **backup strategy**. `cipi yml plan` shows the exact diff, `cipi yml apply` applies it, `cipi yml auto <app> on` reconciles after every successful deploy — from **both** `cipi deploy <app>` and the Git webhook, the latter through one narrowly scoped sudoers rule — and `cipi yml example` prints a commented template. Deploys ignore the file entirely until that opt-in is given; with it on, a release that carries no `cipi.yml` is a quiet no-op, and a file that fails validation is reported by email and never partially applied. Credentials for databases it creates are written to `/home/<app>/shared/cipi-databases.env`, never to the repository.

  **`cipi yml generate <app>`** prints the app's configuration as it stands on the server — aliases, PHP version and per-app settings, its extra databases, its queue workers (read back out of supervisor), the scheduler and the backup profiles it owns — as a ready-to-commit `cipi.yml`, so the file never has to be written from scratch. Cron expressions are rendered back to the friendlier `every: 30m` form where they map cleanly, values are quoted wherever a plain scalar would be misread, and the result is fed back through the validator before printing. Server-wide backup profiles and the app's own database are deliberately left out.

  Because the file arrives over git, it is fail-closed throughout: it can only configure an app that already exists (never create, rename or delete one), its databases must be named `<app>` or `<app>_*` and its backup profiles `<app>` or `<app>-*`, its healthcheck URL must resolve to one of the app's own domains (otherwise a commit could aim the server's five-minute prober at an internal address and read the answer back out of the alert emails), unknown keys are errors, no field carries a shell command or a path to include, and the parser implements a small YAML subset that refuses anchors, aliases, tags, merge keys, block scalars and flow mappings outright.
- **`cipi nginx default-server on|off|status`** — claims whichever of `:80`/`:443` has no default server and closes unmatched requests with an empty reply (444). Enabled on fresh installs and, where nothing else claims it, by migration 5.1.0.
- **`cipi deploy <app> --log[=N]`** shows the timestamped deploy log; `--releases` now lists each release with its date, commit and subject (the directories stay numeric — rollback depends on that ordering).
- **Post-deploy healthcheck.** Once an app has a healthcheck URL (`cipi health set <app>`), the release that just went live is verified right after every deploy — from `cipi deploy` and from the Git webhook alike — and a failure raises `deploy_health_fail` **immediately**. The periodic checker deliberately waits for three consecutive failures before alerting, which is right for a running site and useless for the question "did the push I just made break production?". The probe waits a short grace period (8s for Octane apps, 3s otherwise, or `--grace=N`) and retries five times, so an app that needs a moment to come up is not reported as broken. The verdict never changes the deploy's exit code — the release is live either way — but the alert says so and gives the rollback command. Turn it off per app with `cipi health set <app> --no-postdeploy`; run it on demand with `cipi health postdeploy <app>`.
- **Auto-rollback of an unhealthy release** (opt-in). `cipi health set <app> --rollback-on-unhealthy`, or `cipi deploy <app> --rollback-on-unhealthy` for one deploy, undoes a release that fails its post-deploy healthcheck: the symlink moves back to the previous release, the app is probed again, and **one** email describes the whole sequence — what was published, what it answered, what it was rolled back to and whether that fixed it. The four outcomes are distinguished: recovered, rolled back but still unhealthy (so the cause is probably not the code), the rollback itself failed (the bad release is still live), and there is no earlier release to return to. It is off by default and says so loudly, because **database migrations are not undone** — a release that migrated the schema and then failed can be worse off after a rollback.
- **Deploy notifications now say what was actually deployed.** Success and failure carry visibly different subjects (`Cipi deploy succeeded: <app> release 55 …` / `Cipi deploy FAILED: <app> …`) and a body naming the branch, the release number, the commit hash and subject, its author and date, the duration, the previous release, the deploy log path and the post-deploy healthcheck verdict — on both the CLI and the webhook path. The success mail is now sent **after** verification, so it can never announce a successful deploy while the site is returning 500.
- **New notification triggers**: `backup_stale`, `ini_set`, `yml_apply`, `yml_fail`, and `self_update` — the last one so an unattended nightly update no longer lands without a word. All are toggled with `cipi notifications enable|disable`.
- **Table exclusions in dumps** (`--exclude-tables='*.jobs,*.telescope_*'`), expanded against the live table list on MariaDB and passed straight to `pg_dump` on PostgreSQL.

### Changed

- `cipi backup configure` accepts an empty bucket for local-only backups, and lists Cloudflare R2, Hetzner, DO Spaces, Backblaze B2, Scaleway and MinIO as S3-compatible endpoints.
- `cipi backup prune [app] --weeks=N` keeps working against the pre-5.1 layout, so existing archives and any hand-written cron line still prune.
- README: the install snippet no longer carries a `$` prefix that gets copied with it, and states that it runs **on the server** as a `sudo` user, how to produce the SSH public key it asks for (including on Windows), and what the root password it prints is for.

### Migration

**5.1.0** installs the automatic-deploy wrapper and repoints each app's webhook cron at it, backfills the CLI `99-cipi.ini`, rewrites FPM pools so they inherit the server-wide file, converts the hardcoded nightly backup job into a `default` profile carrying over its existing `--weeks` retention, takes over the backup schedule with the managed crontab block, and claims the `:443` default server when nothing else does.

---

## [5.0.18] — 2026-08-06

### Fixed

- **Panel GUI HTTP 500 after `cipi gui upgrade` / soft update** — path repo for `cipi/gui` defaulted to a **symlink** into `/opt/cipi/cipi-gui`, outside PHP-FPM `open_basedir` (`/opt/cipi/gui/` only). Restore Composer `options.symlink=false` (real copy in `vendor/`), widen `open_basedir` to include `/opt/cipi/cipi-gui/`, reinstall when a symlink is detected, and rewrite the FPM pool after upgrade/update. **Migration 5.0.18** repairs existing panels. Immediate: `cipi gui fix-permissions`.

---

## [5.0.17] — 2026-08-06

### Fixed

- **`cipi self-update` appeared stuck on “Downloading cipi/gui…” until Enter** — interactive TTY + `timeout --foreground curl -s` could stop on stdin (SIGTTIN). GUI tarball sync now uses curl’s own timeouts with stdin closed (`</dev/null`). Composer panel updates set `COMPOSER_ALLOW_SUPERUSER=1` and also close stdin so root/`--no-interaction` runs never wait for a prompt.

---

## [5.0.16] — 2026-08-06

### Fixed

- **`cipi self-update` hung on GUI after API Packagist fix** — `cipi/gui` is **not** on Packagist, so soft update still used a GitHub **VCS** repo and blocked on `Composer VCS repo → https://github.com/cipi-sh/gui`. Now syncs a timed GitHub **tar.gz** into `/opt/cipi/cipi-gui` and installs via **path** repo (`composer require cipi/gui:@dev`). **Migration 5.0.16** unsets stale `repositories.cipi-gui`.

---

## [5.0.15] — 2026-08-06

### Fixed

- **`cipi api update` / self-update API step hung while `cipi api upgrade` worked** — soft update forced a Composer **VCS** repo on `https://github.com/cipi-sh/api` (full git clone/scan). Upgrade installs from **Packagist** dist zips (`composer require cipi/api`), which already has **1.19.1**. Soft update now matches upgrade: unset stale `repositories.cipi-api`, then `composer require cipi/api` from Packagist (or local path). **Migration 5.0.15** drops the VCS entry on existing panel apps.

---

## [5.0.14] — 2026-08-06

### Fixed

- **`cipi self-update` / `cipi api update` hung forever on panel API package update** — bare `ssh-keyscan github.com` (no timeout) blocked before Composer, and VCS `composer update` had no wall-clock limit (stderr was often discarded). Now: timed keyscan + official GitHub host-key fallback, Composer guard (`timeout` + `COMPOSER_PROCESS_TIMEOUT`), timed queue stop/migrate, and `cipi api update` updates **`cipi/api` only** (full rebuild remains `cipi api upgrade`). Self-update delegates to `_api_update_package` / `_gui_update_package` so the first upgrade pass already gets the fix.
- **`systemctl list-unit-files --quiet UNIT` is not an existence check** — it exits 0 even when zero units match, so PostgreSQL (and optional PHP-FPM units) could be treated as present. Detection now uses `systemctl cat` via `systemd_unit_exists` for DB engines and `cipi service`.
- **`cipi db engines`** — prints ASCII `not_installed` instead of an em dash, so API/GUI parsers cannot mis-read the status column.

---

## [5.0.13] — 2026-08-06

### Fixed

- **`cipi self-update` aborted with `_cipi_composer_prepare_github: command not found` and left the panel on HTTP 500** — upgrading from older builds (e.g. v5.0.2) kept the pre-update `self-update`/`common.sh` helpers in memory while sourcing the new `gui.sh`, which called a helper that did not exist yet. After the blanket `chown -R root:root /opt/cipi`, GUI `.env` / storage stayed root-owned and PHP-FPM returned 500. **`lib/gui.sh`** now has the same inline fallback as the API (`_gui_composer_prepare_github`), **`ensure_cipi_gui_permissions`** also restores `.env` ownership, and **`self-update`** always reclaims panel permissions at the end even if the Composer step fails. **Migration 5.0.13** reclaims API/GUI ownership on update.

---

## [5.0.12] — 2026-08-06

### Fixed

- **`cipi php switch` could leave the panel on nginx 502** — it now **rewrites** the API and (when installed) GUI FPM pools onto the target PHP (`listen = /run/php/cipi-api.sock` / `cipi-gui.sock`), removes them from other versions, stops the old FPM to release the socks, recreates `/run/php` + both sockets via the new `php*-fpm`, waits until they exist, and **rolls back** both pools if either socket never appears.

---

## [5.0.11] — 2026-08-06

### Fixed

- **`cipi php switch` failed with `unable to remove '/etc/alternatives/php.dpkg-tmp': Read-only file system`** — same remount-ro class as SMTP/basicauth/vault. Switch now remounts `/`/`/etc` writable before `update-alternatives`, clears stale `*.dpkg-tmp` leftovers, retries once on RO errors, and prints an actionable recovery hint.

---

## [5.0.10] — 2026-08-06

### Fixed

- **`cipi php switch` false failure after a successful CLI switch** — `update-alternatives --set php` often prints `using /usr/bin/phpX.Y …` then exits non-zero when a slave alternative (phar/phpdbg/…) is missing or broken. The panel API treated that as hard failure even though `/usr/bin/php` already pointed at the new version. Switch now verifies the resolved binary and continues when the master link is correct. Re-running switch when CLI is already on the target version still migrates a leftover API FPM pool.

---

## [5.0.9] — 2026-08-06

### Fixed

- **Panel API `PUT /api/php/default` failed with `sudo: a terminal is required to read the password`** — `/etc/sudoers.d/cipi-api` allowed `php list|install|remove` but not **`php switch`**, so `www-data` could not set the system default PHP without a TTY. Added `cipi php switch *` to the whitelist. **Migration 5.0.9** regenerates sudoers on `cipi self-update`.

---

## [5.0.8] — 2026-08-06

### Fixed

- **Panel API `cipi/api` updates** — `cipi self-update` / `cipi api update` now pull **`cipi/api`** from **[GitHub](https://github.com/cipi-sh/api)** via Composer VCS when no bundled `/opt/cipi/cipi-api` copy exists (same model as **`cipi/gui`**). Only runs if the panel API is already installed (`/opt/cipi/api/artisan`); it never installs the API on servers that do not use it. Fixes servers stuck on Packagist while GitHub already has **1.16+**.
- **Non-interactive CLI flags** — `parse_args` strips wrapping quotes from `--key='value'` arguments built by the panel API (`escapeshellarg`), so `cipi smtp configure --host=…` and similar commands receive clean values.
- **Migration 5.0.8** — reduced to a noop (the previous script duplicated self-update and could abort with `ensure_cipi_api_permissions: command not found`).
- **`ssh_dir: unbound variable` during self-update** — `_cipi_composer_prepare_github` / `_api_composer_prepare_github` used `local ssh_dir=… kh="${ssh_dir}/…"`, which under `set -u` expands `ssh_dir` before it is assigned and aborted the API/GUI composer step.

---

## [5.0.7] — 2026-08-06

### Fixed

- **`cipi smtp test` / send failed with `/etc/msmtprc: Read-only file system`** — every send rewrites system `/etc/msmtprc`; when the kernel remounted `/` read-only that redirect aborted (same remount-ro class as basicauth/vault). **`lib/smtp.sh`**: `_smtp_write_rc` and `_smtp_delete` now call **`_cipi_ensure_config_writable`** + probe `/etc` (with `mount -n` remount) and print a clear recovery hint. **Migration 5.0.7** remounts on `cipi self-update` and regenerates `/etc/msmtprc` when SMTP is already configured.

---

## [5.0.6] — 2026-08-06

### Added

- **`cipi api ip-whitelist`** — restrict panel API / MCP clients by IP. Default file `/etc/cipi/api-ip-whitelist` is `*` (allow all). Subcommands: `show` (default), `add`, `remove`, `set`, `allow-all`. Entries: one IPv4/IPv6 or CIDR per line (or comma-separated `--ips=`). `--json` for automation.
- **Non-interactive SMTP** — `cipi smtp configure --host= --port= --user= --password= --from= --to= [--tls=on|off] [--enabled=on|off] [--no-test]`; `cipi smtp status --json` (password never printed); `cipi smtp delete --force`.
- **Healthcheck JSON** — `cipi health list --json`, `cipi health check <app> --json` (includes last state / failcount when present).
- **`cipi app webhook recreate <app> [--rotate-secret]`** — recreate the GitHub/GitLab deploy webhook; optional secret rotation updates `apps.json` + `shared/.env` `CIPI_WEBHOOK_TOKEN`.
- **`--json` on `cipi php list` / `cipi ssh list` / `cipi service list`** — structured output for the panel API.
- **Panel API sudoers** — `php list|install|remove`, `ssh list|add|remove`, `service list|restart`, `status`, `db install|default`, `app webhook recreate`, `smtp status|configure|enable|disable|test|delete`, `api ip-whitelist` (+ args). **Migration 5.0.6** creates the default IP whitelist file and regenerates `/etc/sudoers.d/cipi-api` on `cipi self-update`.

### Fixed

- **`cipi app edit --repository=` recreated deploy key + webhook even when the URL was unchanged** — provider cleanup/setup now runs only when the repository actually changes (same for unchanged `--php` / `--branch`).
- **GitHub/GitLab API `curl` could hang forever** — added `--connect-timeout 10 --max-time 30`.
- **`cipi php remove` hung under the panel API** — confirmation is skipped without a TTY (or with `--force`), matching other non-interactive commands.
- **Clearer error when editing to a PHP version that is not installed** — suggests `cipi php install <ver>`.

---

## [5.0.5] — 2026-08-05

### Fixed

- **`cipi basicauth enable` still failed after 5.0.4 with read-only `/etc/nginx/cipi-basicauth`** — plain `mount -o remount,rw /` often fails while root is still RO (mtab updates / broken fstab UUID lookup). **`lib/vault.sh`**: `_cipi_remount_rw` uses `mount -n` + `findmnt` SOURCE/TARGET, then re-creates `/etc/cipi`; basicauth also probes/remounts the nginx path and prints remount details on failure. **Migration 5.0.5** applies the same recovery on `cipi self-update`.

---

## [5.0.4] — 2026-08-05

### Fixed

- **`cipi app run` always failed with `/usr/bin/env: '--': No such file or directory`** — GNU `env` treats a bare `--` _after_ `NAME=VALUE` assignments as the command to execute (not an option terminator). `app_run` was invoking `/usr/bin/env -C … VAR=1 -- cmd`, so every whitelisted command (including GUI “App commands”) exec’d `--`. Now: `/usr/bin/env -C "$workdir" VAR=… cmd args…`.
- **`cipi basicauth enable` / vault writes on remount-ro root** — when the kernel remounted `/` read-only, `mkdir /etc/nginx/cipi-basicauth` and `vault_write apps.json` failed (`Read-only file system`), while `_basicauth_set_user` still returned success because trailing `chown`/`chmod` used `|| true`. **`lib/vault.sh`**: mutating writes call **`_cipi_ensure_config_writable`** (probe → best-effort `mount -o remount,rw /` → re-probe); read paths keep using **`_cipi_config_writable`** only (no remount on `source` / `db list`). **`lib/app.sh`**: basicauth credential writes fail closed with a clear error if the filesystem stays read-only. **Migration 5.0.4** remounts on `cipi self-update` when `/etc/cipi` is still RO.

---

## [5.0.3] — 2026-08-05

### Added

- **Non-interactive `.env` management** — `cipi app env <app>` still opens nano by default; API/scripts can use `--show` / `--get=KEY` / `--set=KEY=VALUE` / `--unset=KEY` with optional `--json`.
- **Non-interactive Composer `auth.json`** — `cipi auth create|delete <app> [--force]` (skips confirm when no TTY); `cipi auth edit <app> --file=PATH`; `cipi auth show <app> --json`.
- **`cipi app run <app> <cmd> [args…]`** — whitelisted **non-interactive** binaries as the app user (`composer`, `npm`/`npx`/`yarn`/`pnpm`, `ls`/`ll`, `cat`/`head`/`tail`, filesystem helpers, archives, `git`, `php`, `node`, `find`). List with `cipi app run --commands [--json]`. No editors/pagers/shells/REPLs (`nano`, `vim`, `less`, `bash`, `tinker`, …); interactive flags blocked.
- **Structured deploy config** — `cipi app deploy-config <app>` show/edit durable recipe options in `apps.json` (regenerates `deploy.php` — safe alternative to free-form PHP): `--keep-releases=N`, `--migrate`/`--no-migrate`, `--optimize`/`--no-optimize`, `--storage-link`/`--no-storage-link`, `--queue-restart`/`--no-queue-restart`, `--horizon-terminate`/`--no-horizon-terminate`, `--extra-artisan=cmd1,cmd2`, `--node-build` / `--predeploy-snapshot` (and clear flags).
- **Panel API sudoers** — `app env`, `app artisan`, `app run`, `auth create|edit|show|delete` in `/etc/sudoers.d/cipi-api`. **Migration 5.0.3** regenerates sudoers + Laravel/Octane `deploy.php` on `cipi self-update`.

---

## [5.0.2] — 2026-08-05

### Fixed

- **`horizon:terminate` reports `NamespaceNotFoundException` when Horizon is not installed** — Deploy templates always ran `php artisan horizon:terminate` before symlink. With `|| true` the deploy still succeeded, but apps without `laravel/horizon` threw Symfony’s “no commands defined in the horizon namespace”, which exception digests (Flare/Sentry/etc.) reported. Templates now skip artisan unless `vendor/laravel/horizon/composer.json` exists (same guard for `octane:reload` + `laravel/octane`). **Migration 5.0.2** regenerates existing `deploy.php` files.

---

## [5.0.1] — 2026-08-04

### Fixed

- **First deploy fails on `horizon:terminate` / `readlink …/current`** — Deployer resolves `{{current_path}}` with `readlink` before the shell `|| true` can run, so a brand-new app (no `current` symlink yet) aborted at `before('deploy:symlink', 'horizon:terminate')`. Templates now guard with `[ -L {{deploy_path}}/current ]` and call artisan via `{{deploy_path}}/current`. **Migration 5.0.1** regenerates existing `deploy.php` files.

---

## [5.0.0] — 2026-08-04

### Added

- **Optional Laravel Octane (FrankenPHP)** — create Laravel apps that serve HTTP via Octane instead of PHP-FPM, in parallel with classic FPM apps on the same server:
  - **`cipi app create --octane`** or **`--octane=frankenphp`** (Laravel only; rejected with `--custom`)
  - Allocates a localhost port (`8100–8999`), stores `octane` / `octane_port` in `apps.json`
  - Nginx vhost proxies to Octane (`proxy_pass`) and serves static files from `current/public` — no per-app FPM pool
  - Supervisor program `${app}-octane` alongside queue workers; Deployer template `laravel-octane.php` restarts/reloads on deploy
  - `.env`: `OCTANE_SERVER=frankenphp`, `OCTANE_HTTPS=true`
  - Requires `laravel/octane` + `php artisan octane:install --server=frankenphp` in the app repo (Octane starts after the first successful deploy)
- **`cipi app convert <app> --to=octane|fpm`** — convert an existing Laravel app between PHP-FPM and Octane (pool/vhost/supervisor/deployer/`.env`; SSL re-applied when present)
- **Laravel Reverb** — **`cipi app reverb enable|disable|status`**: localhost port `9000–9099`, Supervisor `${app}-reverb`, Nginx `/app` WebSocket proxy, `.env` `REVERB_*`
- **Laravel Horizon** — **`cipi worker horizon enable|disable|status`**: mutually exclusive with `queue:work` workers; deploy runs `horizon:terminate` + `cipi-worker` restart
- **Scheduler CLI** — **`cipi schedule on|off|status <app>`** (crontab `schedule:run` already existed; now manageable; `schedule` in apps.json)
- **Node build on deploy** — **`cipi app edit --node-build='npm ci && npm run build'`** / **`--no-node-build`**; Deployer runs `.deployer/node-build.sh` after vendors (fail-closed; validated command)
- **`cipi app clone <src> --domain=…`** — staging as a new app (`[--name=] [--branch=] [--with-db|--no-db]`); sets `cloned_from`; does not copy webhook/git IDs
- **Pre-deploy DB snapshot** — opt-in via **`predeploy_snapshot`** / **`cipi deploy --snapshot`** / **`--snapshot-required`**; dump under `/var/log/cipi/backups/`; code rollback does not auto-restore DB
- **Resource limits** — **`cipi app limits <app>`** (`--fpm-max-children`, `--memory-limit`, `--octane-workers`, `--worker-procs`) with hard caps
- **SSL DNS-01 (Cloudflare)** — **`cipi ssl dns set --provider=cloudflare --token=`** then **`cipi ssl install <app> --dns=cloudflare [--wildcard]`**; HTTP-01 remains default
- **HTTP healthchecks** — **`cipi health set|unset|check|list`**; cron every 5 minutes; notify `health_fail` after 3 consecutive failures
- **`apps-public.json`** — also exposes `reverb`, `reverb_port`, `horizon`, `schedule`, `node_build`, `cloned_from`, `predeploy_snapshot`, `limits`, `health_url`, `health_expect`, `ssl_dns_provider`

---

## [4.8.1] — 2026-08-03

### Fixed

- **`cipi self-update` stuck on Migration 4.7.16** — the historical migration used `|` as the `sed` delimiter while the replacement contained `|| true`, so `sed` aborted with `unknown option to s` and left the server at the previous version (files already copied). **4.7.16** now no-ops when `common.sh` has no bare init `chmod`, and uses `#` delimiters when patching. Unblocks upgrades from versions below 4.7.16 (e.g. 4.7.14 → 4.8.x).

---

## [4.8.0] — 2026-08-02

### Added

- **`cipi www`** — manage www/apex aliases and canonical redirects:
  - **`cipi www add <app>`** — add the counterpart host (`www.` + apex, or apex when primary is already `www.*`)
  - **`cipi www force-to-root <app>`** — 301 redirect `www.domain` → `domain` (auto-adds the missing alias)
  - **`cipi www force-from-root <app>`** — 301 redirect `domain` → `www.domain`
  - **`cipi www clear <app>`** / **`cipi www status <app>`** — clear or inspect redirect state
  - State lives in `apps.json` (`www_redirect`); `_create_nginx_vhost` emits a dedicated redirect server block (ACME path kept public). Survives vhost regeneration; SSL is re-applied via `certbot install --redirect`.
- **`cipi ssl force <app>`** — re-apply HTTP → HTTPS redirect for an app that already has a Let's Encrypt cert (no new issuance). Also set automatically by **`cipi ssl install`** (`force_https` in `apps.json`).
- **Multi-engine databases (MariaDB + PostgreSQL)** — MariaDB stays native on **3306**; optional PostgreSQL on **5432**:
  - **`cipi db install pgsql`** / **`cipi db uninstall pgsql|mariadb`** — install or remove a non-default engine (data destroyed on uninstall)
  - **`cipi db default mariadb|pgsql`** — server-wide default used when `--engine` is omitted
  - **`cipi db engines`** — show installed engines, ports, and default
  - **`cipi db create|list|delete|backup|restore|password`** accept **`--engine=mariadb|pgsql`**
  - **`cipi app create --engine=pgsql`** (interactive prompt when creating Laravel apps); `.env` + connection URL match the engine
  - App metadata stores `engine`; backup/sync/reset-db-password follow it
  - **`cipi reset db-password [--engine=]`** resets the root password for the chosen (or default) engine
  - **`cipi service`** recognizes **`postgresql`** (aliases: `pgsql`, `postgres`)

### Changed

- **`cipi alias add|remove`** — after regenerating the vhost, re-apply SSL with `certbot install --redirect` (same pattern as basicauth/suspend) so HTTPS is not dropped.
- **`apps-public.json`** — projection now includes `www_redirect`, `force_https`, and `engine`. **Migration 4.8.0** regenerates it, nests legacy `databases.json` under `mariadb`, backfills `engine=mariadb` on apps, and refreshes the panel API sudoers whitelist.

---

## [4.7.23] — 2026-07-25

### Changed

- **`cipi help`** — main help is now a short index grouped by area (Core, Apps & deploy, Security, Panel, Ops). Full command lists live in topic help: **`cipi help <topic>`** (e.g. `app`, `deploy`, `gui`) or **`cipi <command> help`**. Use **`cipi help all`** for the previous monolithic dump.

---

## [4.7.22] — 2026-07-25

### Fixed

- **`cipi smtp` Permission denied / AppArmor** — msmtp cannot use **`/etc/cipi/.msmtprc`** (setgid + AppArmor deny read on **`/etc/cipi/*`**), cannot run **`passwordeval`** helpers like **`cat`**, and cannot write custom log paths under **`/var/log`**. Send now uses only system **`/etc/msmtprc`** (`root:msmtp` **640**) with an embedded password — no `-C`, no `passwordeval`, no `logfile`. Legacy **`/etc/cipi/.msmtprc`** is removed. Configure/test show real msmtp errors and check host reachability. **Migration 4.7.22**.

---

## [4.7.21] — 2026-07-25

### Fixed

- **`cipi smtp` → `msmtp: /etc/cipi/.msmtprc: Permission denied`** — Debian/Ubuntu ship **`msmtp` setgid** (`msmtp` group). After setgid the process can no longer traverse **`/etc/cipi`** (**750** `root:cipi-api`) or read vault secrets via **`passwordeval`**. Cipi now clears the setgid bit on the msmtp binary (mail is only sent as root). **Migration 4.7.21** applies this on existing servers and regenerates `.msmtprc`.

---

## [4.7.20] — 2026-07-25

### Fixed

- **`cipi smtp configure` / `cipi smtp test` failed with working credentials** — several msmtp integration bugs:
  - Password was written via an **unquoted heredoc**, so `$` / backticks in passwords were shell-expanded and corrupted before msmtp saw them.
  - `.msmtprc` stored the password in cleartext; msmtp then **refused the file** when permissions were not strictly `0600` (common after group changes under `/etc/cipi`).
  - Hardcoded `tls_trust_file /etc/ssl/certs/ca-certificates.crt` made send fail when that path was missing; trust file is now used only if present.
  - `tls_starttls` stayed `on` even when TLS was disabled.
  - Test failures hid the real msmtp error (`2>/dev/null`) and did not detect an unreachable host/port.
- SMTP now uses **`passwordeval`** (`lib/cipi-smtp-pass.sh`) so the password stays in encrypted `smtp.json` only; configure/test print the msmtp error and check TCP reachability. **Migration 4.7.20** regenerates `.msmtprc` on existing servers.

---

## [4.7.19] — 2026-07-23

### Fixed

- **`cipi deploy` password prompt / `Permission denied (publickey,password)`** — new apps created under umask `002` got `~/.ssh` as **`775`** (group-writable). OpenSSH **StrictModes** then refused pubkey auth with `Authentication refused: bad ownership or modes for directory /home/<app>/.ssh`, so Deployer's localhost SSH fell through to a password prompt. **`cipi app create`** now forces **`chmod 700 ~/.ssh`**; **Migration 4.7.19** repairs existing apps on **`cipi self-update`**.
- **`cipi app delete` left orphan Linux users / homes / SSH keys** — `userdel -r … || true` often failed silently when cron or other processes still held the UID, so `/home/<app>` (and `~/.ssh` deploy keys) stayed on disk after the app was removed from `apps.json`. Delete now kills leftover processes, falls back to `rm -rf /home/<app>`, and runs **`purge_orphan_app_users`** to sweep other Cipi-looking leftovers not in `apps.json`. **Migration 4.7.19** / **`cipi self-update`** also purge orphans.

---

## [4.7.18] — 2026-07-14

### Fixed

- **`cipi db list` on Ubuntu 25.10+ / 26.04** — **Migration 4.7.18** completes what **4.7.16** / **4.7.17** left incomplete:
  - **Read-only `/etc/cipi`** — **`lib/common.sh`** / **`lib/vault.sh`**: **`_cipi_config_writable`**, **no init `chmod`**, **`_cipi_safe_chmod`**; migration re-installs lib from self-update bundle (or GitHub) when needed. Fixes **`HTTP 503: chmod … Read-only file system`** from **`cipi-cli db list`**.
  - **sudo-rs sudoers** + **API `open_basedir`** — re-applied idempotently.
  - **`mount -o remount,rw /`** when `/etc/cipi` is read-only; refresh **`apps-public.json`**; **`sudo cipi db list`** smoke test.
- **`cipi db list` missing databases** — **`lib/db.sh`** now uses **`information_schema.schemata`** so **empty** databases (fresh **`cipi db create`**, pre-migrate app DBs) show as **0 MB**.
- **`cipi db list` silent MariaDB failures** — surfaces vault/MariaDB errors instead of a blank table.

---

## [4.7.17] — 2026-07-14

### Fixed

- **Panel API on Ubuntu 25.10+ / 26.04 (consolidated)** — **Migration 4.7.17** applies in one **`cipi self-update`** pass:
  - **sudo-rs sudoers** — rewrites **`/etc/sudoers.d/cipi-api`** via **`lib/cipi-api-sudoers.sh`** (`cipi db restore *` instead of `* *`).
  - **Log viewer / `CipiLogReader`** — API PHP-FPM **`open_basedir`** now includes **`/usr/local/bin/`** so **`is_executable()`** on **`cipi-read-app-logs`** and **`cipi`** no longer fatals before **`sudo`** fallback.
  - **Read-only `/etc/cipi`** — **`common.sh`** / **`vault.sh`** guards (shipped in **`lib/*.sh`**); migration verifies **`_cipi_config_writable`** is present.

---

## [4.7.16] — 2026-07-14

### Fixed

- **Panel API / `sudo cipi` failing on read-only `/etc/cipi`** — sourcing **`common.sh`** always ran **`chmod 700 /etc/cipi`**, recreated **`apps-public.json`** ( **`vault_read apps.json`** + write), and initialized missing vault files — all requiring writes under **`/etc/cipi`**. On a read-only root (kernel **`remount-ro`**, dual-boot NTFS left dirty, etc.) that aborted even read-only commands like **`cipi db list`**, with errors such as **`chmod: Read-only file system (os error 30)`**, **`apps-public.json: Read-only file system`**, or **`vault: failed to decrypt apps.json`**. Added **`_cipi_config_writable`**; init **`chmod`**/**`mkdir`**, **`ensure_apps_json_api_access`**, and **`vault_init`** are now best-effort when **`/etc/cipi`** cannot be written. Fix ships in **`lib/common.sh`** / **`lib/vault.sh`** on **`cipi self-update`** (verified by **migration 4.7.17**).

---

## [4.7.15] — 2026-07-14

### Fixed

- **Panel API broken on Ubuntu 25.10+ (`sudo-rs`)** — `/etc/sudoers.d/cipi-api` used `cipi db restore * *`, which **sudo-rs** rejects (`wildcards are not allowed in command arguments`). The invalid rule made **sudo** ignore the whole file, so **`www-data`** could not run any whitelisted API command (`I'm afraid I can't do that`). Replaced with **`cipi db restore *`** (trailing `*` only, per sudo-rs). Centralized the whitelist in **`lib/cipi-api-sudoers.sh`**. **Migration 4.7.15** rewrites sudoers on existing servers via **`cipi self-update`**.

---

## [4.7.14] — 2026-07-07

### Fixed

- **Backup fails on large apps when `/tmp` is tmpfs** — `cipi backup run` wrote gzipped DB dumps and file archives under `/tmp`, which on many servers is a small RAM-backed tmpfs. Staging now defaults to **`/var/tmp`** (disk). Override with **`tmpdir`** in `backup.json` (set via `cipi backup configure`) or **`CIPI_BACKUP_TMPDIR`**. Fixes [#500](https://github.com/cipi-sh/cipi/issues/500).

---

## [4.7.13] — 2026-07-03

### Added

- **Weekly PHP security patch check** — PHP packages are excluded from `unattended-upgrades` (managed by Cipi). **`cipi php upgrade`** runs **`apt-get update`** and **`--only-upgrade`** on all installed **`php*`** / **`libphp*`** packages, restarts affected PHP-FPM pools, and emails when upgrades were applied (**`php_upgrade`** trigger). Root crontab: **Sunday 03:30** via **`cipi-cron-notify`**. Log: **`/var/log/cipi/php-upgrade.log`**. **Migration 4.7.13** adds the cron on existing servers and runs the check immediately (2026-07 PHP 8.x security release).

---

## [4.7.12] — 2026-07-01

### Security

- **SQL injection in `cipi db` commands** — `_db_delete`, `_db_backup`, `_db_restore`, and `_db_password` (**`lib/db.sh`**) interpolated the `<name>` argument (and, for delete/password, the stored `user` field) directly into `mariadb -e` statements without validation, unlike `_db_create` which already validated `name`. A crafted database name (e.g. containing a quote or backtick) could break out of the SQL string/identifier context and execute arbitrary statements as the MariaDB **root** user; `_db_create --user=` was also unvalidated, allowing the same injection at creation time. Added **`validate_db_name()`** (**`lib/common.sh`**) and applied it to `name`/`user` in every `_db_*` function, including the vault-stored `user` fallback used by delete/password.
- **PHP code injection via `cipi app create --repository=` / `--branch=` and `cipi app edit`** — these values were substituted unsanitized into the single-quoted PHP string literals `set('repository', '...')` / `set('branch', '...')` when generating each app's **`deploy.php`** (**`lib/app.sh`**, **`lib/deployer/{laravel,custom}.php`**); the existing `sed` escaping only handled sed metacharacters, not the PHP string delimiter. A crafted branch/repository value (e.g. `x'); system('...'); //`) could break out of the string literal and inject arbitrary PHP — executed as the app's Linux user on every deploy (manual, cron, or webhook-triggered), reachable even via a REST API token scoped only to `apps-edit`. Added **`validate_git_branch()`** and **`validate_git_repository()`** (**`lib/common.sh`**, restricted charset) and enforced them in `app_create` and `app_edit` before the values are written anywhere.

No migration required — both fixes are input-validation only and take effect immediately after `cipi self-update`; no existing app/database configuration needs to be regenerated.

---

## [4.7.11] — 2026-07-01

### Added

- **Setup post-install guide** — after the credentials summary, **`setup.sh`** now prints a short step-by-step guide for the optional **Panel API** (`cipi api <domain>` → `cipi api ssl` → `cipi api token create`) and **Web GUI** (`cipi gui <domain>` → `cipi gui ssl`), including DNS hints and what each layer does.

---

## [4.7.10] — 2026-07-01

### Added

- **`cipi app logs read <app>`** — paginated log snapshot for the panel API (**`GET /api/apps/{name}/logs`**) with **`--type=`**, **`--page=`**, **`--per-page=`**; emits **`===CIPI_LOG_FILE:…===`** markers. Wired as **`cipi app logs read`** subcommand (distinct from interactive **`cipi app logs`** tail).

### Fixed

- **GUI log viewer still empty for Laravel logs on servers that already ran migration 4.7.8** — **`open_basedir`** on the API PHP pool blocks reads under **`/home/*`**, so log content must be fetched via **`sudo cipi app logs read`**. **Migration 4.7.10** ensures **`/etc/sudoers.d/cipi-api`** whitelists that command (and **`cipi-read-app-logs`**) on existing servers.

---

## [4.7.9] — 2026-07-01

### Fixed

- **Panel API still could not read Laravel log files after 4.7.8** — traverse ACLs on **`shared/storage/logs`** were not enough when log files are **`app:app` 664**. **`ensure_app_logs_permissions`** now grants **`u:cipi:r`** on each **`*.log`** file (and clears stale ACLs first). **Migration 4.7.9** retrofits all known apps on **`cipi self-update`**.

---

## [4.7.8] — 2026-07-01

### Added

- **`/usr/local/bin/cipi-read-app-logs`** — root helper for paginated tail/head of app log globs under **`/home/*/logs/`** and **`/home/*/shared/storage/logs/`** (path-validated; used by the panel API via sudo).

### Fixed

- **GUI log viewer could not read files under `/home/*` from the API** — first sudoers pass for **`www-data`**: **`cipi-read-app-logs *`** plus suspend/basicauth entries from 4.7.6. **Migration 4.7.8** installs the helper and rewrites **`/etc/sudoers.d/cipi-api`** on existing servers.

---

## [4.7.7] — 2026-07-01

### Fixed

- **GUI apps list always showed “Suspend” / wrong Basic Auth state** — **`apps-public.json`** (API read model for **`GET /apps`**) omitted **`suspended`** and **`basic_auth`** from the projection even though they live in **`apps.json`**. **`_update_apps_public`** now includes both flags. **Migration 4.7.7** regenerates **`apps-public.json`** on **`cipi self-update`**.

---

## [4.7.6] — 2026-07-01

### Fixed

- **Panel Basic Auth / Suspend failing with `sudo: a terminal is required to read the password`** — the panel runs as **`www-data`** and calls **`sudo cipi basicauth enable|disable|status`** (ability `apps-basicauth`) and **`sudo cipi app suspend|unsuspend`** (ability `apps-suspend`), but these were missing from the **`/etc/sudoers.d/cipi-api`** whitelist, so `sudo` prompted for a password and failed without a TTY. Added them to the whitelist. **Migration 4.7.6** applies the same fix on existing servers via **`cipi self-update`**.
- **`cipi basicauth disable` refusing with `Basic auth is not enabled` while auth was still live** — when **`basic_auth`** in **`apps.json`** got reset without regenerating the vhost (Nginx kept enforcing the old **`auth_basic`** block and the htpasswd file lingered), disable relied on the flag alone and left the app stuck protected. It now also disables when the htpasswd file exists, so it always cleans up the file and regenerates the vhost.
- **Panel DB delete / restore and deploy rollback hanging on a `[y/N]` prompt** — **`cipi db delete`**, **`cipi db restore`** and **`cipi deploy --rollback`** always called **`confirm`**, whose blocking **`read`** never returns under the API/UI job runner (no TTY), so the job hung forever showing `Delete database 'x'? [y/N]:`. They now skip confirmation when **`--force`** is passed **or** stdin is not a terminal (matching **`cipi app delete --force`**).

---

## [4.7.5] — 2026-07-01

### Changed

- **GUI package source** — **`cipi gui`** now installs and updates **`cipi/gui`** from **[GitHub](https://github.com/cipi-sh/gui)** via Composer VCS (`dev-main`). The **`cipi-gui/`** directory was removed from this repo (GUI lives in its own repository). PHP-FPM **`open_basedir`** is simplified to **`/opt/cipi/gui/`** only. **Migration 4.7.5** migrates existing servers and removes the legacy **`/opt/cipi/cipi-gui`** bundle.
- **`cipi gui update`** — now runs **`composer update cipi/gui`**, **`migrate --force`**, and **`cipi:gui-refresh-theme`** (when available). New subcommand **`cipi gui refresh-theme`** for theme-only reloads.

### Added

- **`cipi gui remove`** — uninstall the web control panel when configured (Nginx, FPM, cron, SSL, Laravel app, vault config). Alias **`uninstall`**; **`--force`** skips confirmation.

### Fixed

- **`cipi gui reset-user`** — fixes login failing after reset (**`These credentials do not match our records`**) caused by **double password hashing** (Laravel 12 **`hashed`** cast + **`Hash::make()`** in **`cipi/gui`**'s **`--reset`**). Always resets via **`lib/gui-reset-admin.php`** (plain password + session purge). Payload written under **`storage/app/`** as **`www-data`**.
- **`cipi gui` / `gui upgrade` install** — fixes **`getcwd: cannot access parent directories`** when the shell cwd was inside **`/tmp/cipi-gui-build`** or **`/opt/cipi/gui`** during **`rm -rf`**. Build dir moved to **`/var/tmp/cipi-gui-build.*`** with **`_gui_cd_safe`** before destructive ops; **`open_basedir`** includes **`/var/tmp/`**.

---

## [4.7.3] — 2026-06-30

### Fixed

- **GUI `open_basedir` still blocking `/opt/cipi/cipi-gui/` on existing servers** — **`cipi gui fix-permissions`** now runs a full **`_gui_repair_runtime`**: copies **`cipi/gui`** into **`vendor/`** (`symlink: false` + `composer reinstall`), rewrites the FPM pool with **`/opt/cipi/cipi-gui/`** in **`open_basedir`**, and clears caches. **Migration 4.7.3** applies the same repair on **`cipi self-update`**.
- **GUI app detail 500 (`Undefined variable $name`)** — **`AppDetail::mount()`** now accepts the **`{name}`** route parameter (`mount(string $name)`).

---

## [4.7.2] — 2026-06-30

### Fixed

- **GUI giant icons / broken layout** — the inline CSS subset was missing size utilities used in Blade (`h-9`, `h-12`, `h-16`, `mx-auto`, `text-surface-600`, `bg-surface-900/50`, …); SVGs without matching rules rendered at full browser default size. Added the missing utilities plus safe SVG defaults in **`cipi/gui`** `partials/styles.blade.php`.
- **GUI Livewire / Alpine JS conflicts** — **`layouts/app.blade.php`** loaded Alpine from jsDelivr on top of Livewire 3’s bundled Alpine, breaking `wire:click`, polling, and `x-data` toasts. Removed the duplicate script tag.
- **GUI HTTPS / Livewire** — Nginx vhost now passes **`HTTP_X_FORWARDED_PROTO`** and **`HTTPS`** to PHP-FPM so Laravel generates correct URLs behind TLS. **Migration 4.7.2** patches existing vhosts in place (preserves certbot SSL blocks) and updates **`cipi/gui`**.

---

## [4.7.1] — 2026-06-30

### Fixed

- **GUI HTTP 500 (`open_basedir` / `CipiGuiServiceProvider`)** — the `cipi-gui` PHP-FPM pool allowed only `/opt/cipi/gui/`, but Composer's path repository symlinked `cipi/gui` from `/opt/cipi/cipi-gui/`, so autoload failed at runtime. **`lib/gui.sh`** now sets **`open_basedir`** to include **`/opt/cipi/cipi-gui/`**, configures the path repo with **`symlink: false`** (package copied into `vendor/`), and refreshes the FPM pool on **`cipi gui update`** / **`fix-permissions`**. **Migration 4.7.1** retrofits existing servers.

---

## [4.7.0] — 2026-06-30

### Added

- **`cipi gui`** — optional web control panel for managing one or more Cipi servers via the REST API ([cipi/gui](https://github.com/cipi-sh/gui)). **`cipi gui <domain>`** provisions a Laravel host at **`/opt/cipi/gui`** (dedicated PHP-FPM pool, Nginx vhost, scheduler cron), **prompts interactively for admin email and password** (password policy: min **12** chars, upper + lower + digit + special, max **4** identical chars in a row), and stores config in **`/etc/cipi/gui.json`**. Subcommands: **`ssl`**, **`update`** (soft `composer update`), **`upgrade`** (full rebuild), **`status`**, **`fix-permissions`**, **`reset-user`** (rewrite admin email/name/password and clear 2FA; same password policy; alias **`reset-password`**). Session login with optional TOTP 2FA; no local queue worker — remote async jobs are polled via the managed servers' **`cipi api`**. The **`cipi/gui`** Composer package is bundled at **`/opt/cipi/cipi-gui`** (same model as **`cipi-api`**). Requires **`cipi api`** enabled on each managed server with a token covering the full ability set.

---

## [4.6.7] — 2026-06-10

### Fixed

- **`setup.sh` failed on fresh VPS when `unattended-upgrades` holds the apt lock** — the typical flow (new VPS → paste the install command) often collides with the first automatic security update, so the very first `apt-get` could exit immediately with _Could not get lock_ and abort the install. **`setup.sh`** now waits up to **300s** for the lock on every **`apt-get`** via **`DPkg::Lock::Timeout`**, shows a short _System updates in progress…_ message when the lock is already held, and writes **`/etc/apt/apt.conf.d/00cipi-lock-timeout`** so later steps (PPA, NodeSource, cron) inherit the same timeout. **`set -o pipefail`** was added so piped installers (e.g. NodeSource) cannot fail silently. **`lib/php-apt.sh`**: direct **`dpkg -i`** (Sury keyring) uses **`cipi_wait_for_dpkg_lock`** because dpkg does not honour the apt timeout; removed **`|| true`** on that path so a broken keyring install stops instead of continuing with missing PHP packages. **Migration 4.6.7** applies the apt.conf snippet on existing servers.

---

## [4.6.6] — 2026-06-10

### Fixed

- **`setup.sh` MariaDB / PHP on Ubuntu 26.04 (resolute)** — the installer still always added the MariaDB.org **11.4** repo and **`ppa:ondrej/php`**, which have no **`resolute`** suite yet (_Release file not found_ at _Installing MariaDB…_). `setup.sh` now bootstraps **`lib/php-apt.sh`** (curl from GitHub when `/opt/cipi` does not exist), sanitises broken third-party sources left by a partial install, uses **`mariadb_setup_apt_repo`** (MariaDB.org when available, otherwise **Ubuntu main** — 11.8.x on 26.04), and **`php_setup_apt_sources`** (ondrej → **packages.sury.org** → archive). **`mariadb_setup_apt_repo`** / **`mariadb_apt_source_label`** added to **`lib/php-apt.sh`**.

---

## [4.6.5] — 2026-06-10

### Fixed

- **Self-update stuck on 4.6.2–4.6.4 (readonly / unset `CIPI_*`)** — `lib/api.sh` assigned `CIPI_API_ROOT` / `CIPI_API_CONFIG` as `readonly` without guards, so sourcing `api.sh` inside migrations could abort the loop; guards now match `common.sh`. **`self-update`** exported `CIPI_LIB=…` after the main binary had already marked `CIPI_LIB` / `CIPI_CONFIG` / `CIPI_LOG` readonly (`CIPI_LIB: readonly variable` at line 64) — it now uses `export CIPI_LIB CIPI_CONFIG CIPI_LOG` (by name) plus `CIPI_API_ROOT` default. **`cipi-cron-notify`**, **`cipi-auth-notify`**, and **`cipi-app-notify`** use the same guard pattern. **Migration 4.6.5** idempotently repairs hybrid `lib/*.sh` on disk (skips plain `CIPI_*=` heredoc lines in `app.sh`; pure bash, mawk-safe).

---

## [4.6.4] — 2026-06-10

### Fixed

- **`common.sh` CIPI_LIB when sourced outside `cipi`** — Migrations and other callers that `source common.sh` without going through the main binary left `CIPI_LIB` unset, so `source "${CIPI_LIB}/vault.sh"` failed mid–self-update (notably migration **4.6.3** after token-abilities / api.sh steps). `common.sh` now derives `CIPI_LIB` from its own path via `BASH_SOURCE` when unset (same pattern as `CIPI_CONFIG` / `CIPI_LOG`), with no hardcoded `/opt/cipi/lib`.
- **Migration runner hygiene** — `self-update` exports `CIPI_LIB`, `CIPI_CONFIG`, and `CIPI_LOG` before running migrations, runs each migration under `set -euo pipefail`, and prints a clear _migration failed — version not updated_ message instead of a raw bash traceback.
- **Partial 4.6.3 recovery** — Servers stuck at **4.6.2** with libs already copied from 4.6.3 can re-run `cipi self-update`: migration **4.6.3** remains idempotent; **4.6.4** verifies the path fix and completes any remaining cron / notifications steps. Emergency pre-release patch: `lib/fix-common-readonly.sh` now also applies the `CIPI_LIB` derive block.

---

## [4.6.3] — 2026-06-10

### Added

- **`cipi notifications`** — granular email trigger control when SMTP is configured. **`cipi notifications list`** shows every event grouped by category (apps, deploy, SSL, aliases, PHP, security, cron, …) with on/off status; **`enable` / `disable <trigger>`**, **`enable-all`**, **`disable-all`**, and **`reset`** toggle what gets emailed. All triggers are **on by default**; events are always logged to **`/var/log/cipi/events.log`** regardless. Config: **`/etc/cipi/notifications.json`**. **`cipi_notify()`** and the PAM / cron / webhook helpers (`cipi-auth-notify`, `cipi-cron-notify`, `cipi-app-notify`) respect the trigger map. New notifications were added for actions that previously only logged (aliases, SSL, deploy success/rollback, PHP install/remove, DB create/delete, workers, API, git, sync, services). **Migration 4.6.3** seeds `notifications.json` on existing servers.

### Changed

- **`cipi api token create` ability list** — reads `token-abilities.txt` from the panel API package (includes **`status-view`**, **`apps-suspend`**, **`apps-basicauth`**, and all other REST abilities). **`lib/migrations/4.6.3.sh`** retrofits existing servers: writes `/opt/cipi/api/token-abilities.txt` and patches `lib/api.sh` when it still has the legacy 14-line hardcoded list.
- **Nightly panel API update** — **`/usr/local/bin/cipi-api-update`** runs **`cipi api update`** (soft `composer update` + migrations) every night at **04:30** via **`/etc/cron.d/cipi-api`**, wrapped with **`cipi-cron-notify`** for failure alerts. Log: **`/var/log/cipi-api-update.log`**.

---

## [4.6.2] — 2026-06-09

### Added

- **Change primary domain via `cipi app edit --domain=`** — you can now rename an app's primary domain without recreating it: **`cipi app edit <app> --domain=<new>`** validates the new name (format + uniqueness), promotes it to primary, moves the previous primary into **aliases** (so the old URL keeps working), regenerates the Nginx vhost, updates **`APP_URL`** in `shared/.env` when present, refreshes the **GitHub/GitLab webhook** URL when git integration is auto-configured (deploy key unchanged), and **re-issues Let's Encrypt** when a certificate already existed for the old primary (otherwise it reminds you to run `cipi ssl install` once DNS for the new domain is ready). Promoting an existing alias to primary works too (e.g. swap `app.example.com` ↔ `www.example.com`). Composable with the existing `--php`, `--branch`, and `--repository` flags.

---

## [4.6.1] — 2026-06-04

### Changed

- **Composer upgraded to 2.10.1+** — servers provisioned earlier kept whatever Composer build the `getcomposer.org` installer shipped at the time (some as old as **2.9.x**), which lags the current stable 2.x release. `setup.sh` now enforces a Composer **2.10.1** floor on fresh installs: after running the installer it checks the reported version and, when below the floor, runs `composer self-update --2` (falling back to a pinned `self-update 2.10.1`). **Migration 4.6.1** applies the same guard to existing servers on `cipi self-update` — it self-updates the system Composer (`/usr/local/bin/composer`) to the latest stable **2.x** when below **2.10.1**, and is idempotent (servers already at/above the floor are skipped).

---

## [4.6.0] — 2026-06-04

### Changed

- **Supported Ubuntu releases** — fresh installs via `setup.sh` now accept **Ubuntu 24.04 or 26.04 only** (no other version, including interim releases). The initial requirements check uses an exact `VERSION_ID` match instead of a `24.04+` floor.

---

## [4.5.12] — 2026-06-04

### Fixed

- **PHP install / `apt-get update` failed on Ubuntu 26.04 (resolute)** — `setup.sh` and `cipi php install` always added **`ppa:ondrej/php`**, but Launchpad does not publish a **`resolute`** suite yet, so `apt-get update` failed with _Release file not found_ (including on re-runs at _Installing base packages_ when a broken PPA source was left from a partial install). Cipi now probes PHP APT sources per codename: when Launchpad ondrej has a suite (**noble**, **jammy**, …) it uses the PPA as before; when it does not (**resolute** / Ubuntu 26.04) it configures **[packages.sury.org](https://packages.sury.org/php/)** instead (same maintainer, co-installable **`php8.3` / `php8.4` / `php8.5`** — multi-PHP works on 26.04); if neither repo is available, it falls back to **Ubuntu main** (single version). **`lib/php-apt.sh`** centralises the logic; `setup.sh` bootstraps it before the first `apt-get update` and sanitises stale broken sources; **`cipi php install`** uses the same helper. **Migration 4.5.12** removes a leftover broken ondrej source and wires up packages.sury.org where needed.

---

## [4.5.11] — 2026-06-04

### Fixed

- **MariaDB install failed on Ubuntu 26.04 (resolute)** — `setup.sh` always added the MariaDB.org **11.4** APT repo using `$(lsb_release -cs)`, but that repository does not publish a **`resolute`** suite yet, so `apt-get update` failed with _Release file not found_. The installer now probes the repo for a valid `Release` file per codename: when the suite exists (e.g. **noble**, **jammy**) it uses MariaDB.org 11.4 as before; when it does not (e.g. **resolute** / Ubuntu 26.04) it skips the third-party repo and installs **MariaDB from Ubuntu main** (11.8.x on 26.04). A leftover broken `/etc/apt/sources.list.d/mariadb.list` from a failed run is removed automatically.

---

## [4.5.10] — 2026-06-04

### Fixed

- **Fresh install failed after nginx.org package install** — the official nginx.org DEB does not create `/etc/nginx/sites-available/` or `/etc/nginx/sites-enabled/` (Debian/Ubuntu convention only), so `setup.sh` aborted with _No such file or directory_ when writing the default vhost. `setup.sh` now creates those directories (and `/var/www/html`) and removes the stock `/etc/nginx/conf.d/default.conf` so it does not conflict with Cipi's default server block. **Migration 4.5.10** applies the same layout fix on existing servers (idempotent).

---

## [4.5.9] — 2026-06-04

### Security

- **Nginx upgraded to mainline 1.29.8+ (HTTP/2 bomb mitigation)** — a newly disclosed remote DoS dubbed [HTTP/2 bomb](https://thehackernews.com/2026/06/new-http2-bomb-vulnerability-allows.html) chains HPACK header amplification with a zero-byte HTTP/2 flow-control window so the server never frees allocated memory; nginx fixed this in **1.29.8** with the **`max_headers`** directive (default 1000). Ubuntu 24.04's distro nginx (1.24.x) does not include that fix, so Cipi now installs and upgrades nginx from the **[nginx.org mainline APT repository](https://nginx.org/en/linux_packages.html#Ubuntu)** (pinned with `99nginx` preferences) instead of the Ubuntu archive. Fresh installs via `setup.sh` get mainline nginx out of the box; existing servers receive **migration 4.5.9** on `cipi self-update`, which adds the repo, upgrades the package, and rewrites `/etc/nginx/nginx.conf` with `max_headers 1000`. The Ubuntu-only **`libnginx-mod-http-headers-more-filter`** module (used for `more_clear_headers`) is removed — it is incompatible with nginx.org packages; **`server_tokens off`** and per-vhost **`fastcgi_hide_header X-Powered-By`** remain in place. Nginx stays on the existing unattended-upgrades blacklist (Cipi-managed upgrades only).

---

## [4.5.8] — 2026-06-02

### Added

- **App suspend / unsuspend** — take any app (Laravel or custom) offline without deleting it: **`cipi app suspend <app>`** replaces the app's Nginx vhost with a generic static suspension page served as **HTTP 503**, and **`cipi app unsuspend <app>`** restores the normal vhost. State lives in `apps.json` (`suspended`), and `_create_nginx_vhost` renders the suspended vhost whenever the flag is set, so suspension **survives vhost regeneration** (alias add/remove, PHP edit) and `certbot install` clones it into the `:443` server block — **HTTPS is suspended too**. The ACME challenge path (`/.well-known/acme-challenge/`) is kept public so SSL issuance/renewal keeps working while a site is offline, and toggling re-runs `certbot install` (no new issuance, no rate-limit risk) so HTTPS is never dropped. The offline page is a shared, self-contained static page at `/var/www/cipi-suspended/index.html`, created on demand on first suspend; `no-store` cache headers and `noindex,nofollow` keep suspended pages out of caches and search engines. The suspended state is shown in `cipi app show` (Status), `cipi app list` (yellow dot + `(suspended)`) and `cipi domains` (a yellow `⏸ suspended` marker per row plus a count in the footer), and is cleared automatically when the app is deleted. This unblocks the **WHMCS module's Suspend/Unsuspend** lifecycle, which previously had no Cipi endpoint to call (see [cipi-sh/whmcs](https://github.com/cipi-sh/whmcs)).

---

## [4.5.7] — 2026-06-02

### Fixed

- **Valkey install used the wrong package name** — `setup.sh` and migration 4.5.6 installed `valkey`, but on Ubuntu 24.04 the daemon package is **`valkey-server`** (source `valkey`; binaries `valkey-server` + `valkey-tools`). On servers that had already updated to 4.5.6 the switch aborted with _"valkey package not available"_ and left `redis-server` running (no data touched). Since 4.5.6 has already shipped and a migration can't be re-run, `setup.sh` is corrected to `valkey-server` and **migration 4.5.7 performs the full, corrected Redis → Valkey switch itself** (self-contained: reuse password, preserve the RDB/AOF dataset, purge `redis-server`, install `valkey-server` + `valkey-tools`, restore data, rewrite `server.json`/blacklist). It adds extra safety nets: it **auto-enables the `universe` component** when the package isn't found (via `add-apt-repository` if present, otherwise by editing the deb822/legacy APT sources directly — no `software-properties-common` needed) and re-checks; it runs a **post-start health check** (`PING` → `PONG` with the password) and, if Valkey doesn't come up healthy (or can't be installed), **rolls back to `redis-server` restoring both the saved password and the dataset**, so the server is never left without a working cache backend. The dataset snapshot is kept until the switch is verified, then cleaned up. Idempotent — servers already on Valkey skip it.

---

## [4.5.6] — 2026-06-02

### Changed

- **Redis → Valkey** — Cipi now provisions **Valkey** (the BSD-licensed, Redis-compatible fork shipped in Ubuntu 24.04 Universe as `valkey-server` + `valkey-tools`) instead of `redis-server`. Valkey speaks the same RESP protocol on the same port (`127.0.0.1:6379`) and honours the same `requirepass`/`bind` directives, so **apps need zero changes**: the `phpredis` extension and existing `REDIS_*` `.env` values keep working as-is. `setup.sh` installs and configures Valkey (`/etc/valkey/valkey.conf`, service `valkey-server`); `cipi service …` manages `valkey-server` (with `redis-server`/`redis`/`valkey` accepted as aliases); credentials live under `valkey_user`/`valkey_password` in `server.json` (legacy `redis_*` keys are still read as a fallback). **`cipi reset valkey-password`** replaces `cipi reset redis-password` (the old name stays as an alias).
- **Migration 4.5.6 — automatic Redis → Valkey switch for existing servers** — on `cipi self-update`, servers still running `redis-server` are migrated to Valkey **reusing the current password** (recovered from `server.json` or `/etc/redis/redis.conf`), so no app `.env` needs editing. It first verifies the `valkey` package is installable (so a server that can't obtain it keeps its working cache backend untouched), **preserves the dataset** (forces an RDB `SAVE` and snapshots `dump.rdb`/AOF, restored into Valkey's data dir after install — Valkey reads the Redis 7.2 RDB/AOF format, so cache/sessions/queued jobs survive), then stops and **purges** `redis-server` (avoiding any apt Conflicts/Replaces ambiguity between the two packages) before installing and configuring Valkey on the same port with the same `requirepass`/`bind`, and rewrites `server.json` (`redis_*` → `valkey_*`) and the unattended-upgrades blacklist. If the install fails it restores `redis-server` with the saved password, so the server is never left without a cache backend; otherwise rollback is a plain `apt install redis-server` (the password lives in `server.json`). The migration is idempotent and safe to re-run.

---

## [4.5.5] — 2026-06-02

### Added

- **`cipi domains` — global domain/alias map** — a new top-level command that lists **every** domain and alias across all apps in a single table: **DOMAIN**, owning **APP**, **KIND** (`primary`/`alias`), **TYPE** (`Laravel`/`Custom`), **PHP** version, **DOCROOT** (`public` for Laravel, `/<docroot>` for custom), Git **BRANCH**, **LAST DEPLOY** as a human-relative age (`just now`, `10m ago`, `2h ago`, `3d ago`, `2w ago`, `2mo ago`, `2y ago` — derived from the mtime of the app's `current` symlink, which Deployer atomically re-points on every successful deploy; `-` when never deployed), per-name **SSL** status (`✓`/`✗`, detected from `/etc/letsencrypt/live/<domain>`), and the Git **REPOSITORY** (or `(SFTP only)` for custom apps with no repo). Rows are sorted by domain and a footer summarises totals (domains, apps, certs), making it easy to audit the whole mapping or spot a domain that's still missing a certificate — complements the per-app `cipi alias list <app>`.
- **`ll` shell alias for app users** — the `.bashrc` generated for every new app user (Laravel and custom) now defines `alias ll='ls -al'` for quicker directory listings over SSH. **Migration 4.5.5** retro-fits existing apps: it appends the alias to each app's `~/.bashrc` once (only when missing, preserving ownership), so apps created before 4.5.5 get it on the next `cipi self-update`.

---

## [4.5.4] — 2026-06-02

### Changed

- **PHP < 8.3 can no longer be installed** — Cipi now bundles **Deployer 8** (the current major, downloaded as the latest `deployer.org/deployer.phar`), which requires **PHP >= 8.3**. Because `dep` is executed with the _app's_ PHP version (`/usr/bin/php${php_ver} /usr/local/bin/dep deploy …`), running the v8 phar under PHP 7.4/8.0/8.1/8.2 would break every deploy. To prevent that mismatch at the source, **`validate_php_version` now accepts only `8.3`, `8.4`, `8.5`**, so `cipi php install`, `cipi php switch`, `cipi app create` and `cipi app edit` reject older versions with a clear message. The PHP recipes (`lib/deployer/{laravel,custom}.php`) are PHP-based and unchanged in Deployer 8, so no recipe migration is needed. Legacy installs are still detectable and removable: **`cipi php remove`** uses the new **`validate_php_version_known`** helper (7.4–8.5) so you can clean up a pre-4.5.4 server with e.g. `cipi php remove 8.1`.

### Added

- **Deploy-time guard for apps still on PHP < 8.3** — restricting _installs_ doesn't help servers that already host apps pinned to old PHP. **`cipi deploy <app>`** and **`cipi deploy <app> --rollback`** now call `_deploy_assert_php_compat`, which checks the **actually installed** Deployer major (`deployer_major_version`, parsed from `dep --version`): only when **Deployer 8+** is present _and_ the app's PHP fails `validate_php_version` does it abort **before** invoking `dep`, with a clear "upgrade to 8.3/8.4/8.5" message instead of a cryptic phar parse error. Under Deployer 7 it's a no-op (those apps still deploy). **Migration 4.5.4** performs the same check once at update time — gated on Deployer 8+ — and prints the list of affected apps so operators know exactly what to upgrade (it changes nothing).

---

## [4.5.3] — 2026-06-02

### Fixed

- **Panel API HTTP 500 after every self-update (the _real_ root cause)** — `lib/self-update.sh` runs `chown -R root:root /opt/cipi` on each update (including the nightly 03:50 cron), which also re-roots the Laravel panel app under `/opt/cipi/api`. With `storage/`, `database/` and `bootstrap/cache/` owned `root:root`, PHP-FPM (`www-data`) can no longer open `storage/logs/laravel.log` or write the SQLite DB — Laravel then fatals _while trying to log the error_ (`UnexpectedValueException: ... laravel.log ... Permission denied`), so the browser only sees a bare `HTTP ERROR 500`. The compensating `www-data` re-chown lived **inside** the `cipi-api` package block, which is skipped when `/opt/cipi/cipi-api` is absent (package installed from Packagist) — so the panel stayed broken after each update. This is what the 4.5.0/4.5.1 work (FPM pool, sessions, job/metrics pruning) never addressed, because those targeted _symptoms_, not the ownership reset. Fix: `cipi self-update` now calls **`ensure_cipi_api_permissions` unconditionally right after the root chown**, and **`lib/migrations/4.5.3.sh`** repairs already-broken servers (reclaims `storage`/`database`/`bootstrap-cache`/`.env` for `www-data`, clears stale root-owned config cache, restarts FPM + queue). Immediate manual fix on an affected server: `cipi api fix-permissions && systemctl restart php8.5-fpm`.

---

## [4.5.2] — 2026-06-02

### Added

- **HTTP basic auth for apps** — protect any app (Laravel or custom) behind an Nginx username/password prompt: **`cipi basicauth enable <app> [--user=NAME] [--password=PASS]`**, **`cipi basicauth disable <app>`**, **`cipi basicauth status <app>`**. Credentials are stored in `/etc/nginx/cipi-basicauth/<app>.htpasswd` (hashed with `openssl passwd -apr1`, no `apache2-utils` needed); state lives in `apps.json` (`basic_auth`). The `auth_basic` directives are injected into the app's `location` blocks by `_create_nginx_vhost`, so protection survives vhost regeneration (alias add/remove, PHP edit) and certbot clones it into the `:443` block — HTTPS is covered too. ACME challenges stay public (auth is injected per-location, not at server level), and toggling re-runs `certbot install` (no new issuance, no rate-limit risk) so HTTPS is never dropped. Removed automatically on `cipi app delete`. Distinct from `cipi auth` (Composer `auth.json`).

### Fixed

- **Panel API still 500s "after a while"** — 4.5.1 wired up the panel scheduler and pruned `cipi-job-logs`, `cipi_jobs`/`failed_jobs`, and the WAL, but missed the last unbounded-growth source: the `cipi-api` package's `cipi:record-server-metrics` runs **every minute** (~1440 rows/day) and **no job ever prunes the metrics table**. Within a few months it reaches hundreds of thousands of rows; the dashboard / `/api` server endpoints full-scan it on every load until a query crosses PHP-FPM's `request_terminate_timeout` (300s), the worker is `SIGKILL`'d mid-request, and the browser gets an opaque `HTTP ERROR 500` — intermittent at first, then constant. **`cipi-api-maintain`** now prunes the server-metrics table to **14 days** as well (table + timestamp column auto-discovered from the SQLite schema, so it stays correct across package versions), then runs the `wal_checkpoint(TRUNCATE)`. **`lib/migrations/4.5.2.sh`** retrofits existing servers: rewrites the maintenance helper and runs an immediate prune + WAL truncate so operators don't wait until 04:15.
- **Self-update backups filling `/opt`** — `cipi self-update` copied `/opt/cipi` to `/opt/cipi.bak.<timestamp>` before every run (including daily cron @ 03:50) but never deleted old copies. After `self-update`, Cipi now keeps only the **7 newest** `cipi.bak.*` directories and removes the rest.

---

## [4.5.1] — 2026-05-21

### Fixed

- **Panel API: recurring 500s on `/` and `/api/*` while user apps stayed up** — 4.5.0 fixed the _acute_ FPM saturation symptom, but the _chronic_ cause was untouched: the `cipi-api` Laravel package (v1.7.0+) registers scheduled commands (`cipi:prune-job-logs` daily @ 03:30, `cipi:record-server-metrics` every minute) and the cipi installer **never wired up `* * * * * php artisan schedule:run` for `/opt/cipi/api`** — user apps had it via their per-user crontab; the panel did not. Over weeks of operation this produced:
  - `storage/app/cipi-job-logs/{uuid}.log` accumulating forever (one file per deploy / artisan / MCP / `sudo cipi db …` call invoked via the API), eventually exhausting disk space or inodes → `fopen()` failures surfaced as opaque 500s on the panel while per-app vhosts (separate pool, separate writes) kept serving.
  - `cipi_jobs` and `failed_jobs` rows accumulating forever in the panel SQLite, slowing every authenticated request and bloating WAL.
  - `database.sqlite-wal` growing unbounded — `PASSIVE` auto-checkpoints don't reclaim space under concurrent FPM + queue writers.
  - Laravel session files piling up under the default `file` driver. The welcome route's `web` middleware writes one file per anonymous hit (bots, uptime monitors); GC is probabilistic (2/100) so low-traffic panels effectively never GC. Once the sessions dir grew large enough, `scandir()` stalled FPM workers past `request_terminate_timeout`.

  Fixed by wiring the Laravel scheduler into system cron for the panel app, adding a daily maintenance job for the SQLite cleanups, and switching the panel to the `array` session driver so the welcome page no longer writes to disk per request.

### Added

- **`/etc/cron.d/cipi-api`** — installed by `_api_setup_cron` (in `lib/api.sh`) and by migration 4.5.1 on existing servers. Two entries: `* * * * *` runs `php /opt/cipi/api/artisan schedule:run` as `www-data` (drives the cipi-api package's scheduled commands); `15 4 * * *` runs `/usr/local/bin/cipi-api-maintain` daily for the SQLite cleanups.
- **`/usr/local/bin/cipi-api-maintain`** — daily maintenance helper. Runs `php artisan queue:prune-failed --hours=336`, deletes `cipi_jobs` rows older than 14 days that are `completed` or `failed` (running/pending are preserved), and runs `PRAGMA wal_checkpoint(TRUNCATE)` to reclaim WAL space.
- **`lib/migrations/4.5.1.sh`** — retrofits installed servers: lays down the two cron files, sets `SESSION_DRIVER=array` in `.env`, prunes accumulated `cipi-job-logs/*.log` older than 14 days, runs an immediate `cipi_jobs` + `queue:prune-failed` + WAL truncate so operators see the benefit without waiting for 04:15, and reloads `cron`. Idempotent.
- **Logrotate for the maintenance log** — `/etc/logrotate.d/cipi-api-maintain` keeps `/var/log/cipi-api-maintain.log` bounded (weekly, 8 rotations, `copytruncate`).

### Changed

- **`SESSION_DRIVER=array`** is now forced in `/opt/cipi/api/.env` on install/update/upgrade/migration (the panel is token-only; persistent sessions only added disk thrash).
- **`api_setup` / `api_update` / `api_upgrade`** all call `_api_setup_cron` and `_api_ensure_session_driver_env` now, so any path through the API installer leaves the cron + env in the correct state.

---

## [4.5.0] — 2026-05-04

### Fixed

- **Panel API: silent 500 under load (no log written)** — Long sync calls in the API (deploy, artisan, MCP, `sudo cipi …`) saturated a too-small PHP-FPM pool (`pm.max_children = 10`); when `request_terminate_timeout = 300` fired, FPM `SIGKILL`'d workers mid-request, so Laravel's exception handler never ran and **nothing reached `storage/logs/laravel.log` or `cipi-api-php-error.log`** — the only trace was in `journalctl -u php<ver>-fpm`. Fixed by enlarging the pool, adding a slowlog (PHP backtrace 30s before the kill), and capturing child stderr in the FPM log.
- **Panel API: `database is locked` 500s** — SQLite default `journal_mode=DELETE` plus Laravel's ~5s `busy_timeout` caused contention between the `cipi-queue` worker and FPM children under burst traffic. Switched the panel SQLite DB to **`WAL` + `synchronous=NORMAL` + `busy_timeout=15000`** (set on every `cipi api setup|update|upgrade` and on existing servers via migration 4.5.0).
- **`cipi-queue` memory drift** — The systemd worker ran `queue:work` indefinitely; long-lived PHP processes leak memory. Now restarted automatically every hour or 200 jobs (`--max-time=3600 --max-jobs=200 --rest=1`).

### Changed

- **PHP-FPM pool for the Panel API** — `_api_create_fpm_pool` (in `lib/api.sh`) and `lib/migrations/4.5.0.sh` now write a tuned pool: `pm.max_children = 25`, `pm.start_servers = 4`, `pm.min_spare_servers = 2`, `pm.max_spare_servers = 8`, `pm.max_requests = 200`, `pm.process_idle_timeout = 60s`, `listen.backlog = 1024`. Added **`request_slowlog_timeout = 30`** with `slowlog = /var/log/cipi-api-fpm-slow.log` and **`catch_workers_output = yes`** so child stderr/fatals land in the FPM log even when a worker dies before Laravel can log. The PHP child `error_log` moved from `/var/log/nginx/cipi-api-php-error.log` (logically Nginx's) to **`/var/log/cipi-api-php-error.log`**, registered in a new `logrotate.d/cipi-api-logs`.
- **Nginx vhost for the Panel API** — `_api_create_nginx_vhost` now sets explicit FastCGI buffers (`fastcgi_buffers 16 32k`, `fastcgi_buffer_size 64k`, `fastcgi_busy_buffers_size 128k`) and adds a local-only `location = /cipi-api-fpm-status` (`allow 127.0.0.1`) used by `cipi api status` to read pool stats.
- **Laravel logging defaults** — `LOG_CHANNEL=stack` and `LOG_STACK=single,stderr` are now forced in `/opt/cipi/api/.env` on install/update/upgrade/migration, mirroring errors to FPM stdout/stderr so they survive a `SIGKILL`'d worker.
- **`cipi api status`** — Now also prints active/idle FPM workers, listen queue depth, and slowlog hits (when present), so operators can see pool saturation at a glance.

### Added

- **`lib/migrations/4.5.0.sh`** — Retrofits installed servers (auto-detects the PHP version actively running the API pool) by rewriting `cipi-api.conf`, `cipi-queue.service`, the Nginx vhost, `.env` log channels, the SQLite pragmas, and the logrotate config. Runs `certbot --nginx --reinstall` when an SSL cert exists, so the redirect/443 block survives the vhost rewrite. Idempotent and safe to re-run.

---

## [4.4.19] — 2026-04-16

### Fixed

- **`cipi app delete` — leftover Linux group blocking recreate** — On app create, `useradd` creates a private primary group named like the user and `usermod -aG "$app" www-data` adds `www-data` to that group. `userdel -r` removes the user and home directory but **does not always** remove the matching group from `/etc/group`. Recreating the same app then failed with `useradd: group <app> exists`. `app_delete` now runs `gpasswd -d www-data "$app"` (drop `www-data` from the group), then `userdel -r`, then `groupdel "$app"`. On servers already in a bad state, clean up manually with `gpasswd -d www-data <app> 2>/dev/null; groupdel <app> 2>/dev/null` before `cipi app create`.

---

## [4.4.18] — 2026-04-06

### Fixed

- **App crontabs wiped by migration 4.4.14** — The `sed` command in migration 4.4.14 used `|` as delimiter while the replacement string contained `||` (bash OR for `cipi-app-notify`). `sed` interpreted the first `|` of `||` as end-of-replacement, failed to parse, and produced empty output — which `crontab -u <user> -` then installed as an empty crontab, wiping both the **Laravel Scheduler** (`schedule:run`) and the **deploy trigger** for every app. Fixed the 4.4.14 `sed` to use `#` as delimiter. **Migration 4.4.18** detects apps missing `schedule:run` and re-creates the full crontab (scheduler + deploy trigger + failure notification).

---

## [4.4.17] — 2026-04-03

### Fixed

- **Panel API database commands / `sudo: a terminal is required`** — `/etc/sudoers.d/cipi-api` allowed `www-data` to run only `cipi app|deploy|alias|ssl` and `cat apps.json`, not **`cipi db`**. Any `sudo cipi db …` from PHP (sync `GET /api/dbs` or queue jobs) therefore asked for a password and failed without a TTY. The whitelist now includes **`db list`**, **`db create`**, **`db delete`**, **`db backup`**, **`db restore`** (two args), and **`db password`**. New installs get this from **`setup.sh`**; existing servers via **migration 4.4.17** (runs on `cipi self-update`).

---

## [4.4.16] — 2026-04-03

### Fixed

- **Panel API readonly SQLite / log permission errors** — Root-run `composer` (e.g. during `cipi self-update`) could leave `database.sqlite` or `storage/logs` owned by root before `migrate`, causing _attempt to write a readonly database_ and Monolog _Permission denied_ on `laravel.log`. Added **`ensure_cipi_api_permissions`** in `common.sh` (chown `storage`, `database`, `bootstrap/cache` → `www-data`, plus **`/opt/cipi/api/.env`** → `www-data`, mode `640`), invoked before API token commands, `api status`, `api update`, and after API install; **`cipi self-update`** now runs full `chown` immediately after `composer update` and runs `vendor:publish` as `www-data`. New command **`cipi api fix-permissions`** for manual repair. **`Migration 4.4.16`** also creates **`www-data`**’s PsySH config dir so **`cipi api status`** (tinker) is reliable.

- **`cipi api status` appeared to hang after Domain** — Status prints **Queue** first. **Laravel** and **cipi-api** versions are read from **`composer.lock`** via **`jq`** (no **`php artisan`** / **`composer show`** bootstrap). Pending job count uses **`sqlite3`** on the panel SQLite DB when **`DB_CONNECTION=sqlite`**; **`tinker`** is only a fallback with a short **`timeout`**. **`timeout`** still applies to rare fallbacks; **`_api_ensure_psysh_home`** on new installs. Servers **already on 4.4.16** before this revision can run **`cipi api fix-permissions`** once (migration does not re-run).

- **`cipi api token create` appeared to hang** — The ability menu ran inside command substitution `$(...)`, so prompts were written to **stdout** (captured) instead of the terminal; `read` waited with no visible UI. Menu and prompt now go to **stderr**; input is read from **`/dev/tty`** when available.

### Changed

- **`cipi api token create` abilities** — The interactive ability list now matches the [Cipi API docs](https://cipi.sh/docs/advanced#cipi-api): added **`deploy-manage`**, **`dbs-view`**, **`dbs-create`**, **`dbs-delete`**, **`dbs-manage`**, and **`apps-view`**. The whiptail fullscreen checklist is replaced by a **plain-terminal** checklist (numbered rows, ✓/· markers, toggle by number, `a`/`n`/`Enter`).

---

## [4.4.15] — 2026-04-03

### Changed

- **Root crontab S3 backup/prune — all apps** — `cipi backup configure` now appends default root cron lines that run **`cipi backup run`** and **`cipi backup prune --weeks=4`** (no per-app name), unless a `cipi backup run` line already exists. **Migration 4.4.15** rewrites existing root crontab entries from `cipi backup run <app>` / `cipi backup prune <app> --weeks=N` to the global form and drops duplicate lines after normalization.

---

## [4.4.14] — 2026-04-03

### Fixed

- **SMTP alerts for webhook/cron deploy failures** — Deploys triggered by `.deploy-trigger` (cipi/agent webhook) ran `dep deploy` as the app user with no notification path; only interactive `cipi deploy` called `cipi_notify`. Added **`/usr/local/bin/cipi-app-notify`**, invoked via `sudo` from the deploy-trigger crontab on non-zero exit, which reads `smtp.json` as root and emails the last lines of `logs/deploy.log`. New Laravel apps get an updated crontab line and sudoers rule; **migration 4.4.14** updates existing apps.

---

## [4.4.13] — 2026-04-02

### Fixed

- **Root-owned Laravel logs (`shared/storage/logs/laravel-*.log`)** — Old logrotate `create 0640 root root` left rotated log files owned by `root:root`. The app user could not read them, breaking `spatie/laravel-backup` (ZipArchive Permission denied) and other tools that access logs. `ensure_app_logs_permissions` now reclaims root-owned files in both `logs/` and `shared/storage/logs/`, restoring ownership to the app user. **Migration 4.4.13** runs this for all apps.

---

## [4.4.12] — 2026-04-02

### Fixed

- **Deployer `writable_dirs`: `set()` instead of `add()`** — The Laravel recipe (`recipe/laravel.php`) already defines `writable_dirs` with `storage` and `storage/logs`; using `add()` appended our list but kept those entries, so `chmod -R` still touched `laravel-*.log`. Changed to **`set('writable_dirs', [...])`** to fully override the recipe defaults. **Migration 4.4.12** regenerates `deploy.php` for all Laravel apps.

---

## [4.4.11] — 2026-04-02

### Fixed

- **Deploy `deploy:writable` / chmod on `storage/logs/*.log`** — Deployer was running `chmod -R` on **`storage`** and **`storage/logs`**, so it tried to change mode on existing `laravel-*.log` files (EPERM with ACLs or other attributes). **`writable_dirs`** now lists only concrete subdirs under `storage` (app, framework, …), **not** the parent `storage` or `storage/logs`. A follow-up task sets **`chmod 775`** on the **`storage/logs` directory only** (no recursive file chmod). **`lib/deployer/laravel.php`** is updated; **migration 4.4.11** regenerates `/home/*/.deployer/deploy.php` from the template for every non-custom app (overwrites local `deploy.php`).

---

## [4.4.10] — 2026-04-02

### Fixed

- **Deploy `deploy:writable` / chmod on `storage/logs/*.log`** — Residual per-file ACLs on Laravel logs (from older Cipi) still caused _Operation not permitted_ during `chmod`. `ensure_app_logs_permissions` now strips file ACLs and default ACL on `logs/` and `shared/storage/logs` **before** re-applying directory-only ACLs for `cipi`. **`cipi deploy <app>`** runs this automatically before Deployer. **Migration 4.4.10** applies the same once on existing servers.

---

## [4.4.9] — 2026-04-02

### Fixed

- **`common.sh` defaults vs readonly `CIPI_*`** — Replaced `: "${CIPI_CONFIG:=...}"` with `if [[ -z "${CIPI_CONFIG:-}" ]]; then … fi` (and the same for `CIPI_LOG`). If a server never completed `self-update` after 4.4.6, `/opt/cipi/lib/common.sh` could still contain a plain `CIPI_CONFIG=…` assignment on line 7; that blocks every `cipi` run until the file is replaced.
- **Stuck servers** — If `cipi self-update` fails before fixing `common.sh`, run once as root: `curl -fsSL https://raw.githubusercontent.com/cipi-sh/cipi/latest/lib/fix-common-readonly.sh | bash` (see `lib/fix-common-readonly.sh`), then `cipi self-update`.

---

## [4.4.8] — 2026-04-02

### Fixed

- **`common.sh` vs readonly `CIPI_CONFIG` / `CIPI_LOG`** — The main `cipi` binary sets these as `readonly` before sourcing `common.sh`; assigning `CIPI_CONFIG=...` caused _readonly variable_. Defaults now use `: "${CIPI_CONFIG:=...}"` / `: "${CIPI_LOG:=...}"` so existing readonly values are left unchanged and migrations still get defaults when unset.

---

## [4.4.7] — 2026-04-02

### Fixed

- **Migration / `common.sh` when sourced standalone** — If `CIPI_LOG` was unset (e.g. migration 4.4.6 sourcing `common.sh`), `mkdir -p "${CIPI_LOG}"` expanded to an empty path. `common.sh` now defaults `CIPI_CONFIG` and `CIPI_LOG` before loading the vault.
- **Deploy `deploy:writable` / chmod on Laravel logs** — ACLs applied with `setfacl -R` and default ACLs on `shared/storage/logs` caused `chmod` to fail with _Operation not permitted_ on existing `laravel-*.log` files. Directory-only ACLs for `cipi` are kept; per-file and default ACLs on that tree are removed. **Migration 4.4.7** clears those ACLs on existing servers and reapplies the corrected layout.

---

## [4.4.6] — 2026-04-02

### Fixed

- **App log access (`logs/`, Laravel `storage/logs`)** — App home directories are `750` (`app:app`), so the `cipi` user could not traverse `/home/<app>/` to read logs without root. Nginx vhost logs are written by `www-data`; logrotate used `create 0640 root …`, so after rotation files could be owned by `root` and no longer writable/readable as intended. New installs and migration **4.4.6** set `logs/` to `app:www-data` with setgid `2775`, apply **ACLs** so `cipi` can traverse the home and read logs, replace logrotate `create` with **`copytruncate`** (keeps correct ownership), and repair existing root-owned log files under `/home/*/logs/`.

### Added

- **`ensure_app_logs_permissions`** in `lib/common.sh` — Called from `cipi app create` and sync app import so new apps get the same layout from day one.

---

## [4.4.5] — 2026-03-23

### Added

- **PHP Redis extension (phpredis)** — The installer and `cipi php install <ver>` now include the `redis` package (`php*-redis`), so the phpredis extension is available for Laravel and other apps using the native Redis client
- **Migration 4.4.5** — On `cipi self-update`, existing servers automatically install `php*-redis` for every PHP version already present (7.4–8.5 with FPM), then reload PHP-FPM

### Changed

- **Post-install summary** — The final screen after `setup.sh` no longer prints the **Stack** block (Nginx, MariaDB, Redis, PHP, Node.js, Composer, Deployer versions); it goes from **Server** (IP, OS) straight to credentials and next steps

---

## [4.4.4] — 2026-03-20

### Added

- **Optional Git for custom apps** — On `cipi app create --custom`, the Git repository prompt can be left empty to provision SFTP-only hosting (no clone): `htdocs` is created with a placeholder page, branch is omitted, and `cipi deploy` explains that there is no repository until you set one with `cipi app edit <app> --repository=...`.

---

## [4.3.3] — 2026-03-18

### Added

- **`cipi app create --custom`** — Creates a custom app with classic deploy (no zero-downtime): code is deployed into `htdocs` (no `current`/`shared` symlinks). During creation you only choose document root (default `/`, or e.g. `www`, `dist`, `public`). Nginx is fixed: `index index.html index.php`, `try_files $uri $uri/ /index.php?$args`, `error_page 404 /404.html` (no prompts for try_files or entry point). Custom apps have no database, no `.env`, no cron, no queue workers, no webhook; post-creation summary shows only SSH, deploy key, and next steps.

### Changed

- **App types** — `cipi app create` now supports only **Laravel** (default) and **`--custom`**.
- **`cipi app show`** — Displays type "Custom" and docroot when applicable; Webhook line is shown only for Laravel apps.
- **`cipi app env`** — Exits with an error for custom apps (no .env).
- **`cipi app reset-db-password`** — Exits with an error for custom apps (no database).
- **`cipi app delete`** — Skips database drop for custom apps (none was created).

---

## [4.3.2] — 2026-03-14

### Added

- **Server IP in app creation summary** — `cipi app create` now shows the server's public IP address right below the domain in the post-creation summary, making it easy to configure DNS records without leaving the terminal
- **MariaDB connection URL in app creation summary** — `cipi app create` now displays a ready-to-use `mariadb+ssh://` connection URL after the database credentials; the URL includes SSH credentials, server IP, database credentials, and database name in a single copyable string (e.g. `mariadb+ssh://user:sshpass@1.2.3.4/user:dbpass@127.0.0.1/user`), useful for connecting from database clients like TablePlus, DBeaver, or Sequel Pro via SSH tunnel

### Changed

- **PHP 8.5 as sole pre-installed version** — The installer now installs only PHP 8.5 instead of both 8.4 and 8.5; PHP 8.5 is the default CLI version and the runtime used by the Cipi API FPM pool; other PHP versions (7.4–8.4) can still be installed on demand via `cipi php install <version>`
- **Default PHP for new apps set to 8.5** — `cipi app create` now defaults to PHP 8.5 when no `--php` flag is provided

### Fixed

- **MariaDB version "N/A" in post-install summary** — `grep -oP` (Perl regex) is not available in all environments; replaced with portable `awk` parsing and redirected stderr to stdout (`2>&1`) since `mariadb --version` may write to stderr

---

## [4.3.1] — 2026-03-12

### Fixed

- **Self-update crash on version upgrade** — The `cipi` main script was read lazily by bash; when `cipi self-update` replaced the file on disk mid-execution, bash would resume reading the new file at the old byte offset, causing `syntax error near unexpected token ';;'` whenever the new version had different line lengths (e.g. added commands); wrapped the entire script in a `{ …; exit; }` block so bash reads it fully into memory before executing, making on-disk replacement safe

---

## [4.3.0] — 2026-03-11

### Added

- **`cipi ban list`** — List all IPs currently banned by fail2ban, grouped by jail
- **`cipi ban unban <IP>`** — Unban a specific IP from all fail2ban jails

### Changed

- **Fail2ban hardening** — Progressive banning with exponential backoff (24h base, doubles each time, 7-day cap); reduced max retries from 5 to 3; added `recidive` jail that bans repeat offenders for 7 days after 3 bans in 24h; migration 4.3.0 upgrades existing installations automatically

---

## [4.2.9] — 2026-03-11

### Added

- **`cipi php switch <ver>`** — Switch the system default PHP version used by root/cipi; migrates the API FPM pool, restarts the API queue worker, and sends email notification; `cipi php list` now shows which version is the system default; `cipi php remove` now blocks removing the system default version

### Fixed

- **App commands use wrong PHP version** — Deployer (`dep`), Composer, and all deploy-related commands now run with the app's configured PHP version (`/usr/bin/phpX.Y`) instead of the system default; affects `cipi deploy`, `cipi deploy --rollback`, crontab deploy triggers, `.bashrc` aliases (`deploy`, `composer`), and `cipi sync import` deploys; Deployer config now explicitly sets `bin/composer` to use the app's PHP; migration 4.2.9 patches all existing apps automatically

---

## [4.2.8] — 2026-03-11

### Fixed

- **MariaDB version detection** — Installation summary showed the mysql client protocol number (e.g. `15.2`) instead of the actual MariaDB server version; replaced deprecated `mysql --version` with `mariadb --version` and proper `Distrib` field parsing

### Changed

- **su elevation notifications** — Restricted `su` email alerts to only the `cipi → root` escalation; all other `su` transitions are now silently ignored to reduce noise

---

## [4.2.7] — 2026-03-10

### Fixed

- **Workers stuck in EXITED** — Supervisor `autorestart=unexpected` (introduced in 4.1.2) prevented workers from restarting after a graceful `--max-time` exit (exit code 0); reverted to `autorestart=true` which is safe because `supervisorctl stop` (used during deploys) puts processes in STOPPED state, which Supervisor never auto-restarts regardless of the `autorestart` setting

---

## [4.2.6] — 2026-03-10

### Fixed

- **Git clone non-interactive** — `setup.sh` and `self-update.sh` now set `GIT_TERMINAL_PROMPT=0` on `git clone` commands to prevent credential prompts in automated/piped environments
- **Sudo notification spam during deploy** — PAM auth notifications were triggered when app users executed `sudo cipi-worker stop/restart` during deploys; `_is_internal()` now detects `/usr/local/bin/cipi` commands and Deployer (`dep`) in the process tree, suppressing notifications for all cipi-initiated sudo operations

### Changed

- **Official repo only** — removed `andreapollastri/cipi` fallback from `setup.sh` and `self-update.sh`; all references now point exclusively to `cipi-sh/cipi`

### Note

If you have issues with `cipi self-update` after 4.2.5, run:
`sed -i 's/^    git clone/    GIT_TERMINAL_PROMPT=0 git clone/' /opt/cipi/lib/self-update.sh`

---

## [4.2.5] — 2026-03-09

### Changed

- **GitHub organization migration** — moved repos to [cipi-sh](https://github.com/cipi-sh/) organization; Composer package names updated from `andreapollastri/cipi-api` → `cipi/api` and `andreapollastri/cipi-agent` → `cipi/agent`
- **Self-update & installer fallback** — `setup.sh` and `self-update.sh` now try `cipi-sh/cipi` first, falling back to `andreapollastri/cipi` for backward compatibility during the main repo transition
- **Migration 4.2.5** — automatically migrates existing installations: replaces old Composer package in the API app and updates crontab references

### Note

Cipi has been moved to organization namespace. If you have issues within self-update command after this version, run:
`sed -i 's/^    git clone/    GIT_TERMINAL_PROMPT=0 git clone/' /opt/cipi/lib/self-update.sh` to fix it!

---

## [4.2.4] — 2026-03-09

### Added

- **Centralized security event log** — all security-relevant events (SSH key changes, app lifecycle, password resets, sudo/su/SSH login, cron failures) are always logged to `/var/log/cipi/events.log` in a compact one-line format, regardless of whether SMTP is configured; `log_event()` helper in `common.sh` and inline logging in PAM and cron notification scripts
- **`su` PAM notifications** — PAM auth notification now covers `su` in addition to `sudo` and `sshd`; alerts include who ran `su`, the target user, SSH key, and client IP; PAM rule added to `/etc/pam.d/su` in both `setup.sh` and migration `4.2.3.sh`
- **Client identity in all notifications** — every email notification sent via `cipi_notify()` now includes a footer with the client IP (`SSH_CLIENT`) and the SSH key name used to authenticate; key name is resolved via `SSH_USER_AUTH` with `auth.log` fallback
- **Sudo command in notifications** — sudo alerts now include the command that was executed (`SUDO_COMMAND`)
- **SSH key rename notification** — email alert when an SSH key is renamed; includes old name, new name, fingerprint, server hostname, and timestamp

### Fixed

- **SSH key fingerprint resolution** — `SSH_USER_AUTH` contains raw key data (`type base64`), not a fingerprint; fixed `_resolve_ssh_key_name()` (PAM script), `_get_session_fingerprint()` (`ssh.sh`) and `_get_session_key_name()` (`common.sh`) to reconstruct the fingerprint via `ssh-keygen -lf -` instead of reading field 3 directly
- **Email `\n` literal** — `_smtp_send` now uses `printf %b` instead of `%s` for the body so escape sequences are interpreted correctly
- **Backup S3 region handling** — `_aws_s3()` now passes `--region` from `backup.json` (defaults to `eu-central-1`); fixes `NoneType is not iterable` errors on S3-compatible APIs when region is empty
- **Crontab setup error** — `setup_cron` no longer fails when no existing crontab is present (`|| true` guard on `crontab -l`)
- **Installer resilience** — `setup_pam` and `setup_cron` failures no longer abort the entire installation; errors are logged with a warning and setup continues

### Changed

- **Privileged-to-inferior suppression** — PAM auth notifications from `cipi`/`root` towards non-sudo app users are now suppressed unless the action is part of an app create/edit/delete lifecycle operation; reduces noise from routine app provisioning
- **Sync push improvements** — uses cipi's ed25519 sync key explicitly (`-i /home/cipi/.ssh/id_ed25519`); rsync failure gracefully falls back to scp; remote Cipi version checked via `sudo cipi version` instead of reading `/etc/cipi/version`; export suppresses manual transfer instructions during push; archive cleaned up after successful import; `scp` examples updated to use `cipi` user
- **SSH key rename logging** — `log_action` now includes old and new key name for rename operations

---

## [4.2.3] — 2026-03-09

### Fixed

- **SSH login notification showing "SSH Key: unknown"** — PAM auth notification script could not resolve the SSH key name on login because `SSH_USER_AUTH` is not yet available in the sshd PAM session context; added fallback that parses `/var/log/auth.log` for the `Accepted publickey` fingerprint and matches it against `authorized_keys` to resolve the key comment/name
- **Email notifications literal `\n`** — all notifications sent via `cipi_notify()` showed literal `\n` instead of line breaks; fixed `_smtp_send` to use `printf %b` for the body so escape sequences are interpreted correctly

### Added

- **SSH key rename notification** — email alert via SMTP when an SSH key is renamed; includes old name, new name, fingerprint, server hostname, and timestamp
- **Client identity in all notifications** — every email notification now includes a footer with the client IP (`SSH_CLIENT`) and the SSH key name used to authenticate; key name is resolved via `SSH_USER_AUTH` with `auth.log` fallback
- **`su` elevation notification** — PAM auth notification now covers `su` in addition to `sudo` and `sshd`; alerts include who ran `su`, the target user, SSH key, and client IP
- **Security event log** — all notification events (SSH key changes, app lifecycle, password resets, sudo/su/SSH login, cron failures) are always logged to `/var/log/cipi/events.log` in a compact one-line format, regardless of whether SMTP is configured; rotated daily with 1-year retention via existing logrotate config

---

## [4.2.2] — 2026-03-08

### Fixed

- **Nginx default host 404** — requests to unconfigured domains (e.g. server IP with random paths) now always serve the "Server Up" page instead of the default nginx 404 error; uses `rewrite` instead of `try_files` for reliable catch-all behavior
- **`cipi ssh list` / `cipi ssh remove` silent exit** — both commands printed the header but no keys; caused by `((i++))` returning exit code 1 when `i=0` (post-increment evaluates to 0 = falsy) under `set -euo pipefail`; fixed with `|| true` guard on all arithmetic increments
- **SSH key comment stripped on setup** — `collect_ssh_key()` used `awk '{print $1, $2}'` to sanitize input, discarding the comment field (third+ column); keys added during install were always stored without their original comment

### Changed

- **PAM auth notifications** — now include SSH key fingerprint/comment for both sudo and SSH login alerts; key is resolved via `ExposeAuthInfo` + `SSH_USER_AUTH`
- **SSH access model** — replaced `AllowUsers cipi` with group-based access (`AllowGroups cipi-ssh cipi-apps`); `cipi` user remains key-only; app users can now SSH directly with username and password via `Match Group cipi-apps` block that enables `PasswordAuthentication` selectively

### Added

- **App lifecycle notifications** — email alerts on app create, edit, and delete; includes server hostname, app name, domain, PHP version, and change details; sensitive data (passwords, tokens, keys) is never included
- **`cipi app reset-password <app>`** — regenerate the SSH password for an app's Linux user; displays new password once and sends email notification
- **`cipi app reset-db-password <app>`** — regenerate the MariaDB password for an app user; automatically updates `DB_PASSWORD` in the app's `.env` file
- **`cipi reset root-password`** — regenerate the root SSH password and update `server.json` in the vault
- **`cipi reset db-password`** — regenerate the MariaDB root password and update `server.json` in the vault
- **`cipi reset redis-password`** — regenerate the Redis password, restart Redis, and update `server.json` in the vault; warns about updating app `.env` files
- **`cipi ssh rename [number] [name]`** — set or change the display name of an SSH key; updates the comment field in `authorized_keys`; interactive selection if called without arguments

### Security

- **Sudoers hardening** — `www-data` sudo access restricted from wildcard (`cipi *`) to an explicit whitelist of API commands only (`app create/edit/delete`, `deploy`, `alias add/remove`, `ssl install`, `cat apps.json`); prevents privilege escalation from a compromised PHP process
- **Command injection fix** — replaced unsafe `eval` with `printf -v` in `read_input()` and `parse_args()` (`common.sh`); user input is no longer interpreted by the shell
- **Sed injection fix** — `branch` and `repository` values are now escaped before interpolation in `sed` commands (`app.sh`); prevents injection via special characters (`|`, `&`, `\`)
- **API command whitelist** — `CipiCliService` now validates commands against an `ALLOWED_COMMANDS` whitelist before executing `sudo cipi`; provides defence-in-depth alongside sudoers

---

## [4.2.1] — 2026-03-08

### Added

- **Non-interactive SSH key input** — `setup.sh` now accepts `SSH_PUBKEY` environment variable for non-interactive installs (e.g. `SSH_PUBKEY="ssh-rsa ..." bash setup.sh`)
- **Random root password** — installer generates a 32-character random root password, saves it in server.json, and displays it in the final summary
- **SSH key setup instructions** — clearer installer prompt: shows accepted key formats (ssh-rsa, ssh-ed25519, ecdsa) for existing keys, and RSA 4096 generation command for new keys

### Security

- **`su` restricted to sudo group** — application users can no longer use `su` to elevate to root or cipi (via `pam_wheel.so group=sudo`)

### Fixed

- **SSH key paste in `curl | bash`** — `read` now reads from `/dev/tty` so interactive input works when setup is piped via curl
- **SSH key sanitization** — automatically strips comments, carriage returns, and extra whitespace from pasted keys before validation
- **SSH service restart on Ubuntu 24.04** — use `ssh` service name with `sshd` fallback for compatibility across distributions
- **server.json missing during SSH hardening** — installer now creates `/etc/cipi/server.json` before writing to it, and MariaDB setup merges instead of overwriting

---

## [4.2.0] — 2026-03-08

### Added

- **SSH hardening at install** — `setup.sh` now asks for an SSH public key during installation (before any package install begins); creates a dedicated `cipi` user as the only SSH entry point; disables root login and password authentication
  - `PermitRootLogin no`, `PasswordAuthentication no`, `PubkeyAuthentication yes`, `AllowUsers cipi`, `MaxAuthTries 3`, `LoginGraceTime 20`, `X11Forwarding no`, `ExposeAuthInfo yes`
  - `cipi` user has passwordless sudo for `/usr/local/bin/cipi *` only
  - Server-to-server ed25519 keypair auto-generated for sync operations
- **`cipi ssh list`** — list all authorized SSH keys for the cipi user with fingerprint, comment, and current-session marker (`<< current session`)
- **`cipi ssh add [key]`** — add an SSH public key (interactive prompt if no argument); validates format, rejects duplicates; sends email notification via SMTP if configured
- **`cipi ssh remove [n]`** — remove an SSH key by number (interactive list if no argument); sends email notification via SMTP if configured
  - **Session safety** — detects the key used for the current SSH session (via `ExposeAuthInfo` + `SSH_USER_AUTH`) and blocks its removal
  - **Last-key safety** — prevents removing the last remaining key to avoid lockout
- **`cipi sync pubkey`** — display this server's sync public key (for server-to-server trust)
- **`cipi sync trust`** — add a remote server's public key to cipi's authorized_keys, enabling passwordless `cipi sync push` between servers
- **SSH key change notifications** — email alerts (via existing SMTP) on every key add/remove, including server hostname, IP, key fingerprint, comment, timestamp, and remaining key count

### Changed

- **Sync default user** — `cipi sync push` now connects as `cipi` (was `root`); remote commands use `sudo cipi` for privilege escalation
- **Sync troubleshooting** — updated help messages to reference `cipi sync trust` and `cipi sync pubkey` instead of `PermitRootLogin yes`
- **Installation summary** — now shows SSH access info (login command, root-login disabled, password-auth disabled) and the server sync public key
- **Sudoers** — `SSH_USER_AUTH` env variable preserved through sudo (`env_keep`) for session key detection
- **Nginx default vhost** — all requests to the server IP now serve the "Server Up" page instead of returning nginx default 404; custom `error_page` directive catches all error codes (400–504) and serves `/index.html`, preventing nginx version leaks in error pages

---

## [4.1.2] — 2026-03-07

### Fixed

- **Worker restart loop during deploy** — Supervisor no longer floods logs with `Could not open input file: /home/<app>/current/artisan` during deployments. Root cause: the worker process exited when the `current` symlink was briefly unavailable during `deploy:symlink`, triggering immediate Supervisor restarts before the new release was in place. Fix: Deployer now stops workers (`workers:stop`) **before** the symlink swap and restarts them **after** (`workers:restart`), ensuring zero restart attempts against a broken symlink
- **`cipi worker stop <app>`** — new CLI subcommand to cleanly stop all Supervisor workers for an app without removing their configuration
- **`cipi-worker stop`** — extended the sudoers-restricted helper to support `stop` action, enabling Deployer tasks to stop workers during deploy without elevated privileges
- **Supervisor `autorestart=unexpected`** — new worker configs now only auto-restart on unexpected exits with `startretries=5` and `startsecs=3`, reducing noise from transient failures
- **Sudoers** — `cipi-worker stop <app>` added to the sudoers whitelist in both `app create` and `cipi sync`

---

## [4.1.1] — 2026-03-06

### Added

- **Security auth notifications** — email alerts on sudo elevation and privileged SSH logins (requires SMTP configured):
  - **Sudo**: notifies when any user successfully elevates to root via `sudo`, including who ran it and from which TTY
  - **SSH login**: notifies when `root` or any sudoer logs in via SSH, including source IP
  - Integrated via PAM (`pam_exec.so`); runs asynchronously to avoid login delays; fails silently if SMTP is not configured
- **Auth notifications: suppress internal sudo events** — sudo notifications triggered by Cipi internal operations (API calls via PHP-FPM, queue workers, cron jobs, systemd services) are now silently skipped; only interactive sudo elevations from real SSH sessions generate alerts
  - Detection via kernel `loginuid` (primary) with process-tree inspection fallback (php-fpm, artisan queue, supervisord, cipi-queue)
- **Auth notifications: resolve "User: unknown"** — the `SUDO_USER` field in sudo alerts now correctly resolves the calling user via `loginuid` when the PAM environment does not propagate `$SUDO_USER`

### Fixed

- **Vault readonly guard** — `vault.sh` could crash with `readonly variable` error when sourced multiple times in the same shell (e.g. during PAM hooks or nested cipi calls)

---

## [4.1.0] — 2026-03-06

### Added

- **Sync: export/import/list** — transfer apps between CIPI servers
- **`cipi sync export [app ...] [--with-db] [--with-storage]`** — export all apps or specific ones to a portable `.tar.gz` archive including configs, SSH keys, deployer config, supervisor workers, and optionally database dumps and shared storage
- **`cipi sync import <file> [app ...] [--deploy] [--yes]`** — import apps from an archive into the current server; recreates users, databases (with new credentials), nginx vhosts, PHP-FPM pools, supervisor workers, crontabs, and deployer configs; selectively import specific apps from a multi-app archive
- **`cipi sync push [app ...] [--host=IP] [--port=22] [--with-db] [--with-storage] [--import]`** — export, transfer via rsync/scp to a remote server, and optionally run import on the remote; interactive prompts for SSH host/port with connectivity test and remote Cipi version check
- **`cipi sync list <file>`** — inspect archive contents without importing (apps, PHP versions, DB/storage inclusion)
- **`--update` mode for import** — when an app already exists on the target, incrementally syncs .env (preserving local DB credentials), database dump (drop + reimport), shared storage, supervisor workers, deployer config, nginx vhost (alias changes), and PHP version changes; new apps are created as before; `push --import` uses `--update` automatically
- Pre-flight checks on import: warns about missing PHP versions, blocks import of apps that already exist (unless `--update`); **domain conflict check** — blocks import if domain or alias is already used by another app on target or by another app in the same import batch
- `.env` DB credentials automatically updated on import with the new server's values
- SSH deploy keys preserved from source (same key works with git provider)
- **Email notifications (optional)** — receive alerts when backup or deploy fails
- **`cipi smtp configure`** — interactive SMTP setup (host, port, user, password, from/to, TLS); supports Gmail, SendGrid, Mailgun, etc.; installs `msmtp` on first use
- **`cipi smtp status`** — show if notifications are enabled and recipient
- **`cipi smtp test`** — send a test email
- **`cipi smtp disable`** / **`cipi smtp enable`** — toggle notifications without losing config
- **`cipi smtp delete`** — remove SMTP config
- Notifications sent automatically on: backup errors (per-app or full run), deploy failures, system cron failures (self-update, SSL renewal)
- `cipi-cron-notify` wrapper — runs system cron jobs and sends email alert on failure
- Config stored in `/etc/cipi/smtp.json`; `smtp.json` included in sync export for migration
- **Vault: config encryption at rest** — all JSON config files (`server.json`, `apps.json`, `databases.json`, `backup.json`, `smtp.json`, `api.json`) are encrypted on disk with AES-256-CBC using a per-server master key (`/etc/cipi/.vault_key`); transparent read/write with backward compatibility for existing plaintext configs; existing servers are automatically migrated on update
- **apps-public.json** — plaintext projection of `apps.json` containing only non-sensitive fields (domain, aliases, php, branch, repository, user, created_at); automatically regenerated on every app change; the `cipi-api` group reads this file instead of the encrypted `apps.json`, so the vault key stays root-only with no privilege escalation
- **Encrypted sync export** — `cipi sync export` now encrypts the archive with a user-provided passphrase (AES-256-CBC); `cipi sync import` and `cipi sync list` transparently detect and decrypt encrypted archives; protects SSH keys, `.env` files, database dumps, and credentials during transfer; all sync commands accept `--passphrase=<secret>` for non-interactive/automated usage (cron, scripts)
- **GDPR-compliant log rotation** — automatic retention policies via logrotate:
  - **Application logs** (Laravel, PHP-FPM, workers, deploy, Cipi system) — **12 months**
  - **Security logs** (fail2ban, UFW firewall, auth) — **12 months**
  - **HTTP / Navigation logs** (nginx access & error) — **90 days**

---

## [4.0.8] — 2026-03-06

### Security

- **apps.json isolation**: app users could read other apps' webhook tokens via shared `www-data` group membership. Introduced dedicated `cipi-api` group — only `www-data` (PHP-FPM) belongs to it, so app SSH users can no longer access `/etc/cipi/apps.json`

### Changed

- `ensure_apps_json_api_access()` now creates and uses a `cipi-api` group instead of relying on the `www-data` group directly
- Migration `4.0.8.sh` fixes permissions on existing servers and restarts PHP-FPM to pick up the new group
- API `.env` now defaults to `APP_ENV=production` and `APP_DEBUG=false` on fresh install and upgrade
- MOTD updated to "Easy Laravel Deployments"

---

## [4.0.7] — 2026-03-06

### Added

- **Git provider integration**: `cipi git` — automatic deploy key and webhook configuration for GitHub and GitLab repositories
- **`cipi git github-token <token>`** — save GitHub Personal Access Token for auto-setup
- **`cipi git gitlab-token <token>`** — save GitLab Personal Access Token for auto-setup
- **`cipi git gitlab-url <url>`** — configure self-hosted GitLab instance URL
- **`cipi git remove-github`** — remove stored GitHub token
- **`cipi git remove-gitlab`** — remove stored GitLab token and URL
- **`cipi git status`** — show configured providers, tokens (masked) and per-app integration status
- **Auto-setup on `cipi app create`**: when a GitHub/GitLab token is configured, Cipi automatically adds the deploy key and creates the webhook on the repository — zero manual configuration needed
- **Auto-migrate on `cipi app edit --repository=...`**: when changing repository, Cipi removes deploy key + webhook from the old repo and creates them on the new one
- **Auto-cleanup on `cipi app delete`**: Cipi removes deploy key + webhook from the repository before deleting the app
- New `lib/git.sh` module with GitHub REST API v3 and GitLab REST API v4 integration (deploy keys + webhooks CRUD)
- `apps.json` extended with optional `git_provider`, `git_deploy_key_id`, `git_webhook_id` fields per app
- `server.json` extended on-demand with `github_token`, `gitlab_token`, `gitlab_url` fields

### Changed

- `cipi app show` now displays git provider integration status (provider, deploy key ID, webhook ID)
- `cipi deploy <app> --key` shows "auto-configured" status when deploy key was added via API
- `cipi deploy <app> --webhook` shows "auto-configured" status when webhook was added via API
- `cipi app create` summary adapts: shows "auto-configured" badge when git integration succeeded, or manual instructions with a setup tip when no token is configured
- Graceful fallback: if no token is configured or the API call fails, Cipi falls back to manual setup (existing behavior) without interrupting the flow

---

## [4.0.6] — 2026-03-05

### Added

- **Global API**: `cipi api <domain>` — configure API at root (e.g. api.miohosting.it), no aliases
- **API SSL**: `cipi api ssl` — install Let's Encrypt certificate for API domain
- **API tokens**: `cipi api token list|create|revoke` — manage Sanctum tokens (abilities: apps-view, apps-create, apps-edit, apps-delete, ssl-manage, aliases-view, aliases-create, aliases-delete, mcp-access)
- **REST API** (Bearer token): `GET/POST/PUT/DELETE /api/apps`, `GET/POST/DELETE /api/apps/{name}/aliases`, `POST /api/ssl/{name}`, `GET /api/jobs/{id}`
- **Async job system**: all write operations (create, edit, delete, SSL, alias add/remove) dispatch background jobs via Laravel queue, returning `202 Accepted` with a `job_id` for polling; GET operations remain synchronous
- **Sync validation**: domain uniqueness, app existence, PHP version, username format and domain format validated synchronously before job dispatch (409/404/422 returned immediately)
- **Swagger/OpenAPI docs** at `/docs` — interactive API documentation via Swagger UI (spec v2.0.0)
- **MCP server** at `/mcp` — requires `mcp-access` ability, tools for app/alias/SSL management (async dispatch with job_id)
- **Dedicated PHP-FPM pool** `cipi-api` for the API (isolated from app pools, up to 10 workers)
- **Queue worker** `cipi-queue` systemd service for processing background jobs (auto-restart, 600s timeout)
- **`andreapollastri/cipi-api` Composer package**: all API logic (controllers, services, models, MCP tools, migrations, views, routes) is now a standalone Laravel package, publishable on Packagist — install via `cipi api <domain>` or `composer require andreapollastri/cipi-api`
- **Welcome page** `welcome.blade.php` — dark/light theme landing page served at `/`
- **`cipi api update`** — soft update: `composer update` on all packages (Laravel minor/patch + cipi-api), re-publishes assets and runs migrations
- **`cipi api upgrade`** — full rebuild: fresh `composer create-project laravel/laravel` + `composer require cipi-api`, preserves `.env`, database, SSL certificates and tokens; keeps old version at `/opt/cipi/api.old` for rollback
- **`cipi api status`** — shows current Laravel version, cipi-api version, queue worker status and pending jobs

### Changed

- `cipi app delete <app> --force` — skip confirmation for non-interactive use
- API read endpoints (GET /apps, GET /apps/{name}, GET /aliases) now read directly from `apps.json` instead of invoking CLI
- API install uses `composer create-project laravel/laravel` + `composer require andreapollastri/cipi-api` instead of overlay copy — easier upgrades to future Laravel versions
- **apps.json API access**: when `cipi api <domain>` is run, Cipi automatically configures `/etc/cipi` and `apps.json` so that www-data (PHP-FPM) can read them — no manual `chmod 644` or sudoers rules needed

---

## [4.0.5] — 2026-03-05

### Fixed

- Nginx "conflicting server name" warnings when domains or aliases were duplicated
- `_create_nginx_vhost` now deduplicates domain + aliases before writing `server_name`
- Primary domain excluded from aliases when reading (handles legacy data where primary was added as alias)
- `cipi app create` rejects creation if the domain is already used by another app
- `cipi alias add` rejects adding an alias that equals the primary domain or is already used by another app
- `cipi ssl install` excludes primary domain from aliases when building Certbot `-d` flags

---

## [4.0.4] — 2026-03-05

### Added

- Redis in the default stack — installed with password, bind to localhost only
- `cipi service` now includes `redis-server` (list, restart, start, stop)
- Redis credentials (user, password) saved in `/etc/cipi/server.json` and shown at end of installation
- Migration 4.0.4 for existing servers: installs Redis and adds `redis-server` to unattended-upgrades blacklist

### Changed

- Redis added to unattended-upgrades package blacklist (managed by Cipi, no auto-upgrade)

---

## [4.0.3] — 2026-03-05

### Fixed

- `cipi app logs` now includes Laravel daily logs (`laravel-YYYY-MM-DD.log`) from `shared/storage/logs/`
- Added `--type=laravel` option to tail only Laravel application logs

---

## [4.0.2] — 2026-03-04

### Added

- `cipi deploy <app> --trust-host=<host[:port]>` — trust a custom Git server by scanning and persisting its SSH host key
- Custom Git server support in the deploy workflow (non-GitHub/GitLab repositories)
- `cipi backup prune [app] --weeks=N` — delete S3 backups older than N weeks, per-app or globally

### Fixed

- Installer (`setup.sh`) fix for edge cases during provisioning

### Changed

- Documentation updated to reflect new deploy and backup commands

---

## [4.0.1] — 2026-03-03

### Changed

- Self-update mechanism revised: version check and install script updated
- Installer link updated to new canonical URL (`cipi.sh/setup.sh`)
- README refreshed (condensed, up-to-date command reference)

---

## [4.0.0] — 2026-03-03

Complete rewrite of the Cipi CLI from the ground up.

### Added

- New modular shell architecture: each domain split into its own library (`lib/app.sh`, `lib/deploy.sh`, `lib/db.sh`, `lib/backup.sh`, `lib/ssl.sh`, `lib/php.sh`, `lib/firewall.sh`, `lib/service.sh`, `lib/worker.sh`, `lib/self-update.sh`, `lib/common.sh`)
- `lib/common.sh` — shared helpers: `parse_args`, `validate_*`, `generate_password`, `read_input`, `confirm`, `log_action`, and app registry helpers (`app_exists`, `app_get`, `app_set`, `app_save`, `app_remove`)
- `cipi service list|restart|start|stop` — full service management for nginx, mariadb, supervisor, fail2ban, php-fpm
- `cipi deploy <app> --unlock` — unlock a stuck Deployer process
- `cipi deploy <app> --webhook` — display webhook URL and token
- `cipi deploy <app> --key` — display the SSH deploy public key
- `cipi deploy <app> --releases` — list available releases
- `cipi deploy <app> --rollback` — roll back to the previous release
- `cipi backup configure` — interactive S3 configuration wizard
- `cipi backup run [app]` — run backup for a specific app or all apps
- `cipi backup list [app]` — list S3 backups per-app or globally (supports multiple S3 providers)
- `cipi self-update [--check]` — update Cipi in place; `--check` shows available version without installing
- `cipi app artisan <app> <cmd>` — run arbitrary Artisan commands
- `cipi app tinker <app>` — open Laravel Tinker for an app
- `cipi app logs <app> [--type=nginx|php|worker|deploy|laravel|all]` — tail app logs by type
- PHP 8.4 and 8.5 support
- `lib/cipi-worker` — standalone helper script for queue worker management via sudoers
- Nginx security headers (`X-Frame-Options`, `X-Content-Type-Options`, `Referrer-Policy`) in generated vhosts
- App registry stored as JSON (`/etc/cipi/apps.json`) with full CRUD via `app_save`/`app_remove`
- Structured action logging to `/var/log/cipi`

### Changed

- `cipi app create` now provisions: Linux user, directories, SSH deploy key, MariaDB database, `.env`, PHP-FPM pool, Nginx vhost, Supervisor worker, crontab (scheduler + deploy trigger), Deployer config, sudoers entry
- Deployer recipe uses `recipe/laravel.php` with automatic `artisan:migrate`, `artisan:optimize`, `artisan:storage:link`, `artisan:queue:restart`, and `workers:restart` hooks
- `cipi app edit` supports `--php`, `--branch`, `--repository` flags and updates all affected config files atomically
- `cipi app delete` performs full cleanup: workers, nginx, php-fpm, database, crontab, sudoers, SSL certificate, home directory
- `cipi alias add/remove` regenerates the Nginx vhost and reloads nginx
- `cipi db` commands (`create`, `list`, `delete`, `backup`, `restore`) rewritten with MariaDB-native tooling
- `cipi ssl install` uses Certbot with all aliases included in the certificate SAN
- `cipi php install` manages PHP-FPM installs per version
- `cipi firewall allow/list` wraps `ufw`
- Removed legacy `lib/commands.sh`, `lib/domain.sh`, `lib/nginx.sh`, `lib/database.sh`
- Removed Redis dependency from the default stack

### Fixed

- SSL Certbot integration with multi-domain vhosts
- Worker restart via supervisor with app-scoped naming
- PHP-FPM pool `open_basedir` set correctly per app
- Deploy key `authorized_keys` and `known_hosts` permissions hardened
