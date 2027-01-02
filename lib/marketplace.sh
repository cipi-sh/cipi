#!/bin/bash
#############################################
# Cipi — Marketplace: ready-made applications, installed and configured
#
#   cipi marketplace [list] [--json]
#   cipi marketplace show <id> [--json]
#   cipi marketplace install <id> --domain= [--user=] [--admin-email=] [--admin-user=]
#        [--admin-password-stdin] [--php=] [--engine=] [--db-host=…|--sqlite]
#        [--imap-host= --smtp-host=] [--ssl] [--yes]
#   cipi marketplace password <app> [--admin-password-stdin]
#   cipi marketplace update <app>
#
# `cipi app create` makes an app and stops there: the repository, the first
# deploy, the settings, the first account and the server's tools are yours.
# An entry of this catalogue is an app where those are known. It is installed
# with the same commands an operator would type — app create, deploy, package
# install, cache — and it is an app like any other afterwards: nothing here
# runs again on its own.
#
# The catalogue is closed. What every entry has to be:
#   * open source, by its own licence file or manifest;
#   * maintained, and in its current version: Cipi installs what the project
#     publishes today, never a copy kept here;
#   * run and tried on a PHP Cipi installs. The server's own when it can be;
#     where a project is not there yet, the newest it takes is installed beside
#     it, said before the yes.
#
# Two kinds:
#   app    a public repository, read over https (cipi app create --public);
#          an update is `cipi deploy <app>`;
#   files  the project's own release in ~/htdocs, with no repository: what each
#          one does with it is in lib/marketplace-files.sh.
#
# Sign-in. Every entry leaves with one administrator: the name given,
# and a password given or generated, printed once and kept nowhere — but
# Roundcube and PrivateBin, which have none. Jirafeau has a password and no
# name, Shlink an API key: "password" and "key" in the catalogue. An account
# a project ships with is never left as it is. Passwords reach the application
# on standard input: a command line is read by every user of the server.
#############################################
# The ARG_ flags are for app_create (lib/app.sh); a ~ in quotes is to be read.
# shellcheck disable=SC2034,SC2088

[[ -z "${CIPI_BIN:-}" ]]       && CIPI_BIN="/usr/local/bin/cipi"
[[ -z "${MP_PASS_MIN:-}" ]]    && readonly MP_PASS_MIN=12
[[ -z "${MP_NODE_MAJOR:-}" ]]  && readonly MP_NODE_MAJOR=22
[[ -z "${MP_CONNECT:-}" ]]     && readonly MP_CONNECT="127.0.0.1"
[[ -z "${MP_PMA_URL:-}" ]]     && readonly MP_PMA_URL="https://www.phpmyadmin.net/home_page/version.json"
[[ -z "${MP_PMA_FILES:-}" ]]   && readonly MP_PMA_FILES="https://files.phpmyadmin.net/phpMyAdmin"
[[ -z "${MP_MATOMO_URL:-}" ]]  && readonly MP_MATOMO_URL="https://api.matomo.org/1.0/getLatestVersion/"
[[ -z "${MP_MATOMO_FILES:-}" ]] && readonly MP_MATOMO_FILES="https://builds.matomo.org"
[[ -z "${MP_SNAPPY_URL:-}" ]]  && readonly MP_SNAPPY_URL="https://snappymail.eu/repository"
[[ -z "${MP_WP_CACHE:-}" ]]    && readonly MP_WP_CACHE="https://github.com/cipi-sh/cache-wp/releases/latest/download/cipi-cache.zip"

# shellcheck source=/dev/null
source "${CIPI_LIB}/marketplace-files.sh"

# ── The catalogue ────────────────────────────────────────────

# In alphabetical order: it is the order they are shown in.
# id|name|kind (app, files)|PHP from|PHP to (empty: no limit)|database (any, mysql, none)|sign-in (email, user, password, key, none)
#   |default app name|what the server needs|branch|build|sign-in page|source|site|licence|tagline
_mp_catalog() {
    cat <<'LIST'
boogle|Boogle|app|8.4||any|email|boogle||main||/login|https://github.com/andreapollastri/boogle|https://boogle.web.ap.it|MIT|Errors and uptime of your Laravel applications
bookstack|BookStack|app|8.3||mysql|email|bookstack||release||/login|https://github.com/BookStackApp/BookStack|https://www.bookstackapp.com|MIT|Documentation and wiki, in books, chapters and pages
checkin|Checkin|app|8.4||any|email|checkin|node|main|npm ci && npm run build|/login|https://github.com/andreapollastri/checkin|https://checkin.web.ap.it|MIT|Single sign-on for your applications (OpenID Connect)
flarum|Flarum|files|8.3||mysql|user|flarum||||/|https://github.com/flarum/flarum|https://flarum.org|MIT|Forum and discussions, light and fast
freescout|FreeScout|files|8.3||mysql|email|freescout||||/login|https://github.com/freescout-help-desk/freescout|https://freescout.net|AGPL-3.0|Help desk and shared mailbox
grocy|Grocy|files|8.5|8.5|none|user|grocy||||/login|https://github.com/grocy/grocy|https://grocy.info|MIT|Groceries, stock and household chores
hackly|Hackly|app|8.3||any|email|hackly|pkg:sec-recon pkg:sec-gitleaks pkg:sec-nuclei pkg:sec-zap pkg:sec-nikto pkg:sec-wpscan pkg:sec-trivy pkg:sec-semgrep pkg:sec-checkov|main||/login|https://github.com/andreapollastri/hackly|https://hackly.web.ap.it|MIT|Security scanner for websites and repositories
indiestats|IndieStats|app|8.4||any|email|indiestats||main||/login|https://github.com/andreapollastri/indiestats|https://indiestats.web.ap.it|MIT|Web analytics without cookies
jirafeau|Jirafeau|files|8.3||none|password|jirafeau||||/|https://gitlab.com/jirafeau/Jirafeau|https://jirafeau.net|AGPL-3.0|Send a file, get a link that expires
kanboard|Kanboard|files|8.3||mysql|user|kanboard||||/login|https://github.com/kanboard/kanboard|https://kanboard.org|MIT|Projects on a Kanban board
kimai|Kimai|files|8.3||mysql|user|kimai||||/en/login|https://github.com/kimai/kimai|https://www.kimai.org|AGPL-3.0|Time tracking and invoices
matomo|Matomo|files|8.3||mysql|user|matomo||||/|https://github.com/matomo-org/matomo|https://matomo.org|GPL-3.0|Full web analytics, on your own server
mediawiki|MediaWiki|files|8.3||mysql|user|mediawiki||||/|https://github.com/wikimedia/mediawiki|https://www.mediawiki.org|GPL-2.0-or-later|The wiki of Wikipedia
moodle|Moodle|files|8.3||mysql|user|moodle||||/login/index.php|https://github.com/moodle/moodle|https://moodle.org|GPL-3.0|Online courses, assignments and quizzes
newsletter|Newsletter|app|8.4||any|email|newsletter|node|main|npm ci && npm run build|/login|https://github.com/andreapollastri/newsletter|https://newsletter.web.ap.it|MIT|Newsletters, subscribers and automations
osticket|osTicket|files|8.3|8.4|mysql|email|osticket||||/scp/login.php|https://github.com/osTicket/osTicket|https://osticket.com|GPL-2.0|Support tickets by email, form and phone
phpservermon|PHP Server Monitor|files|8.3|8.6|mysql|user|monitor||||/|https://github.com/phpservermon/phpservermon|https://www.phpservermonitor.org|GPL-3.0-or-later|Is it up? Checks on websites and services
phpmyadmin|phpMyAdmin|files|8.3|8.6|mysql|user|phpmyadmin||||/|https://github.com/phpmyadmin/phpmyadmin|https://www.phpmyadmin.net|GPL-2.0|MySQL and MariaDB databases in the browser
phpmyfaq|phpMyFAQ|files|8.3||mysql|user|phpmyfaq||||/admin/|https://github.com/thorsten/phpMyFAQ|https://www.phpmyfaq.de|MPL-2.0|Questions and answers, with search
privatebin|PrivateBin|files|8.3||none|none|privatebin||||/|https://github.com/PrivateBin/PrivateBin|https://privatebin.info|Zlib|Texts and secrets encrypted in the browser, that expire
roundcube|Roundcube|files|8.3||mysql|none|roundcube||||/|https://github.com/roundcube/roundcubemail|https://roundcube.net|GPL-3.0|Webmail, the classic one
shlink|Shlink|files|8.4||mysql|key|shlink||||/rest/health|https://github.com/getshlink/shlink|https://getshlink.org|MIT|Short links on your own domain, with statistics
snappymail|SnappyMail|files|8.3||none|user|snappymail||||/?admin|https://github.com/the-djmaze/snappymail|https://snappymail.eu|AGPL-3.0|Webmail for the mail server you already have
snipeit|Snipe-IT|app|8.3|8.5|mysql|user|snipeit||master||/login|https://github.com/grokability/snipe-it|https://snipeitapp.com|AGPL-3.0|IT assets, licences and who has them
tinyfilemanager|Tiny File Manager|files|8.3||none|user|files||||/|https://github.com/prasathmani/tinyfilemanager|https://tinyfilemanager.github.io|GPL-3.0|Files in the browser, in a single page
wordpress|WordPress|files|8.3||mysql|user|wordpress|pkg:wp-cli|||/wp-login.php|https://github.com/WordPress/WordPress|https://wordpress.org|GPL-2.0-or-later|The latest WordPress, with Cipi's page and object cache on
LIST
}

# What it is for, in a few sentences.
_mp_about() {   # <id>
    case "$1" in
        indiestats) echo "Visits, pages, sources, countries and devices of your websites, from one small script, with no cookies and no data sent to anybody else. For who wants the numbers of a site without a consent banner for them." ;;
        checkin) echo "One account for all your applications: they send people here to sign in, with passkeys and two-factor authentication, over OpenID Connect. You manage people, groups and the applications each of them may open. It needs HTTPS: its address is part of every token." ;;
        boogle) echo "Collects the exceptions of your Laravel applications, groups them and tells you, and checks from outside that they answer. A small package in each application sends the errors here instead of to a service." ;;
        newsletter) echo "Lists, subscribers, campaigns and automations, sent through the mail provider you already have (SMTP, Amazon SES and others). Set the sender in Settings before the first campaign." ;;
        hackly) echo "Scans your own websites and repositories for vulnerabilities, leaked secrets and outdated dependencies, with well-known open source scanners, and keeps the findings and the reports. Only for targets you may test." ;;
        wordpress) echo "WordPress with its database, administrator, permalinks and a real cron, the page cache of Cipi with its plugin, and the object cache in Valkey. Plugins and themes are installed from wp-admin as usual; cipi wp updates it, with a way back." ;;
        snappymail) echo "A light webmail for the mailboxes of any IMAP server. It keeps no mail and needs no database. Your mail server's address goes in its admin panel, under Domains; people then sign in with their own mailbox." ;;
        phpmyadmin) echo "Tables, queries, imports and exports of the MySQL and MariaDB databases, in the browser. A password asked by nginx stands in front of it, and root cannot sign in: each database is opened with its own user." ;;
        flarum) echo "A forum of today: discussions that load as you scroll, tags, mentions, likes, private messages, moderation. Extensions are added with Composer in ~/htdocs. Its mail goes to the log until you set a sender in Administration." ;;
        freescout) echo "The mailbox your team answers from: conversations, assignments, notes nobody outside sees, saved replies, and the mail stays in your own mailboxes. Connect the first one in Manage, Mailboxes; mail is fetched every minute." ;;
        grocy) echo "What is in the pantry and until when, shopping lists, recipes, chores and batteries, for a household or a small kitchen. Barcodes are read with the phone's camera. Everything is in a SQLite file of its own." ;;
        jirafeau) echo "Drop a file in the page and send the link: it expires when you say, after one download if you like, with a password if you like. Sending needs the password shown at the end, which also opens /admin.php; whoever has a link needs nothing. No database." ;;
        mediawiki) echo "The software Wikipedia runs on: pages with their whole history, categories, templates, discussions and the visual editor. Everybody reads, only people with an account write, and accounts are made by the administrator: both are two lines in LocalSettings.php." ;;
        moodle) echo "A school in the browser: courses, lessons, assignments, quizzes, marks, forums and certificates, for a class or for thousands of people. It is the largest of this list: give it a server with memory to spare. Set its mail server in Site administration." ;;
        phpservermon) echo "Checks your websites and services every five minutes, keeps the times and the uptime, and writes when one goes down: by email, Telegram, Discord, Pushover or webhook. Its last release is of 2020 and for PHP 7: this is the version in development, which runs on PHP 8, with its libraries updated." ;;
        phpmyfaq) echo "The questions people keep asking, with their answers: categories, full-text search, comments, attachments, several languages, and a form for new questions. The administrator writes under /admin." ;;
        privatebin) echo "Paste a text or a password and send the link: it is encrypted in the browser, so this server cannot read it, and it goes away after a day, a week or one reading. No accounts: anybody who opens the page can write one. It needs HTTPS: browsers encrypt on secure pages only." ;;
        shlink) echo "Short links on a domain of yours, with visits, browsers and referrers, tags, expiry and QR codes. It has no pages: it is used with its API, from the command line, or from its web client (https://app.getshlink.org, which runs in your browser), with the address and the API key shown at the end." ;;
        tinyfilemanager) echo "Upload, download, rename, edit, zip and unzip files from the browser. It sees one folder, ~/shared/files, which the web does not: a file is downloaded through it, by who is signed in, and images have no preview. Its page loads its styles and scripts from public CDNs." ;;
        kanboard) echo "Boards, columns with a limit on work in progress, tasks with subtasks, files and time, automatic actions and a few charts. Plain and quick, for a team that wants the board and nothing around it." ;;
        kimai) echo "Hours by customer, project and activity, for one person or a team, with rates, budgets, reports and invoices from the hours. Time is entered in the browser or through its API." ;;
        matomo) echo "Visits, campaigns, goals, e-commerce and segments of your websites, with the data on your server. For who needs the depth of Google Analytics; for a few numbers and no cookies, IndieStats is lighter. The first website is this one: add yours in Administration." ;;
        osticket) echo "Requests that arrive by email, by form or by phone become tickets, with departments, deadlines, canned answers and a page where people follow theirs. Connect the mailbox in Admin Panel, Emails. People open a ticket on the home page, agents work under /scp." ;;
        roundcube) echo "The webmail most people have already used: folders, address book, search, drag and drop. It needs the IMAP and SMTP servers of your mail when it is installed, and people sign in with their own mailbox: there is no administrator and no other account." ;;
        snipeit) echo "Laptops, phones, licences and accessories: who has what, since when, until when it is under warranty, with labels, check-out by email and an API. Its mail is set with MAIL_* in the app's .env." ;;
        bookstack) echo "A place to write documentation: shelves, books, chapters and pages, a visual and a Markdown editor, search, roles and permissions." ;;
    esac
}

# How a newer version gets there.
_mp_updates() {   # <id> [<app>]
    local app="${2:-<app>}"
    case "$(_mp_f "$1" kind)" in
        app)     echo "cipi deploy ${app} — the current version of its repository, with its migrations" ;;
        files)
            if [[ "$1" == "wordpress" ]]; then echo "cipi wp ${app} update — or wp-admin"
            else echo "cipi marketplace update ${app}"; fi ;;
    esac
}

_mp_row() { local rows; rows=$(_mp_catalog); awk -F'|' -v id="$1" '$1 == id' <<< "$rows"; }

_mp_f() {   # <id> <field>
    local -a c; local n
    IFS='|' read -r -a c <<< "$(_mp_row "$1")"
    case "$2" in
        name) n=1 ;; kind) n=2 ;; php_min) n=3 ;; php_max) n=4 ;; db) n=5 ;; login) n=6 ;;
        user) n=7 ;; needs) n=8 ;; branch) n=9 ;; build) n=10 ;; page) n=11 ;; source) n=12 ;;
        site) n=13 ;; license) n=14 ;; tagline) n=15 ;; *) return 1 ;;
    esac
    printf '%s' "${c[$n]:-}"
}

_mp_need_id() {   # <id> — an entry of the catalogue, or the end of the command
    [[ "${1:-}" =~ ^[a-z][a-z0-9-]{1,31}$ && -n "$(_mp_row "${1:-}")" ]] && return 0
    error "Not in the marketplace: '${1:-}'"
    echo "  What there is: cipi marketplace list" >&2
    exit 1
}

# ── What the server needs ────────────────────────────────────

# cipi package list, read once — by who asks for more than one of them, before
# the subshells that do.
_mp_packages() {
    if [[ -z "${_MP_PKG:-}" ]]; then
        _MP_PKG=$(source "${CIPI_LIB}/package.sh"; package_command list --json 2>/dev/null) || _MP_PKG=""
        [[ -n "$_MP_PKG" ]] || _MP_PKG='{"packages":[]}'
    fi
}
_mp_pkg() { _mp_packages; jq -r --arg id "$1" ".packages[] | select(.id == \$id) | $2" <<< "$_MP_PKG" 2>/dev/null || true; }

# The Node a Laravel app builds its assets with, unless it has one of its own.
_mp_node_major() { local v; v=$(PATH="/usr/local/bin:/usr/bin:/bin" node --version 2>/dev/null || true); v="${v#v}"; printf '%s' "${v%%.*}"; }

_mp_need_ready() {   # <need> → 0 when it is on the server
    case "$1" in
        pkg:*)    [[ "$(_mp_pkg "${1#pkg:}" .installed)" == "true" ]] ;;
        node)     local m; m=$(_mp_node_major); [[ "$m" =~ ^[0-9]+$ ]] && (( m >= MP_NODE_MAJOR )) || [[ -x "/opt/cipi/node/${MP_NODE_MAJOR}/bin/node" ]] ;;
        php:*)    php_is_installed "${1#php:}" ;;
        *)        return 1 ;;
    esac
}

# "<what>|<what for>": printed before anything is installed.
_mp_need_text() {   # <need>
    local id bins ver
    case "$1" in
        pkg:*)
            id="${1#pkg:}"; bins=$(_mp_pkg "$id" '.binaries | join(", ")'); ver=$(_mp_pkg "$id" '.version // ""')
            case "$id" in
                sec-recon) bins="Nmap, dig, whois" ;; sec-gitleaks) bins="Gitleaks" ;; sec-nuclei) bins="Nuclei" ;;
                sec-zap) bins="OWASP ZAP (with a Java runtime)" ;; sec-nikto) bins="Nikto (Perl)" ;; sec-wpscan) bins="WPScan (Ruby)" ;;
                sec-trivy) bins="Trivy" ;; sec-semgrep) bins="Semgrep (Python)" ;; sec-checkov) bins="Checkov (Python)" ;; wp-cli) bins="WP-CLI" ;;
            esac
            printf '%s|%s' "${bins:-$id}${ver:+ ${ver}}" "$(_mp_pkg "$id" .description)" ;;
        node)     printf 'Node.js %s|builds the interface at every deploy' "$MP_NODE_MAJOR" ;;
        php:*)    printf 'PHP %s|with FPM and the extensions Cipi gives every version' "${1#php:}" ;;
    esac
}

_mp_need_install() {   # <need>
    case "$1" in
        pkg:*)  "$CIPI_BIN" package install "${1#pkg:}" --yes < /dev/null ;;
        node)   "$CIPI_BIN" node install "$MP_NODE_MAJOR" < /dev/null ;;
        php:*)  "$CIPI_BIN" php install "${1#php:}" < /dev/null ;;
        *)      return 1 ;;
    esac
}

# ── PHP ──────────────────────────────────────────────────────

_mp_php_in_range() {   # <version> <from> <to, or empty>
    local v="${1/./}" from="${2/./}" to="${3/./}"
    [[ "$v" =~ ^[0-9]+$ ]] || return 1
    (( v >= from )) || return 1
    [[ -z "$to" ]] || (( v <= to ))
}

# The PHP an entry gets: the server's own when the entry runs on it, else the
# highest installed one that it runs on, else the highest there is, to be
# installed. "" when none fits.
_mp_php_pick() {   # <id>
    local from to v
    from=$(_mp_f "$1" php_min); to=$(_mp_f "$1" php_max)
    v=$(php_app_default)
    if php_is_installed "$v" && _mp_php_in_range "$v" "$from" "$to" && [[ -z "$(php_ext_pending "$v")" ]]; then echo "$v"; return 0; fi
    for v in 8.6 8.5 8.4 8.3; do
        if php_is_installed "$v" && _mp_php_in_range "$v" "$from" "$to" && [[ -z "$(php_ext_pending "$v")" ]]; then echo "$v"; return 0; fi
    done
    for v in 8.6 8.5 8.4 8.3; do
        if ! php_is_installed "$v" && _mp_php_in_range "$v" "$from" "$to"; then echo "$v"; return 0; fi
    done
    return 0
}

# Everything an entry needs, PHP included, one per line: "yes|need" when it is
# there, "no|need" when it would be installed.
_mp_needs() {   # <id> <php>
    local need list
    list=$(_mp_f "$1" needs)
    for need in "php:$2" $list; do
        if _mp_need_ready "$need"; then echo "yes|${need}"; else echo "no|${need}"; fi
    done
}

# ── list, show ───────────────────────────────────────────────

_mp_json() {   # [<id>] — the entry, or all of them
    local only="${1:-}" id rows="" needs need state text php
    _mp_packages
    while IFS='|' read -r id _; do
        [[ -z "$only" || "$id" == "$only" ]] || continue
        php=$(_mp_php_pick "$id"); needs=""
        while IFS='|' read -r state need; do
            [[ -n "$need" ]] || continue
            text=$(_mp_need_text "$need")
            needs+=$(jq -nc --arg id "$need" --arg name "${text%%|*}" --arg why "${text#*|}" --argjson installed "$([[ "$state" == yes ]] && echo true || echo false)" \
                '{id: $id, name: $name, why: $why, installed: $installed}')$'\n'
        done < <(_mp_needs "$id" "$php")
        rows+=$(jq -nc --arg row "$(_mp_row "$id")" --arg about "$(_mp_about "$id")" --arg updates "$(_mp_updates "$id")" --arg php "$php" \
            --argjson asks "$(_mp_asks "$id" | jq -Rnc '[inputs | select(. != "")]')" --argjson needs "$(jq -sc . <<< "$needs")" '
            def orNull: if . == "" then null else . end;
            ($row | split("|")) as $c | {
                id: $c[0], name: $c[1], tagline: $c[15], about: $about, kind: $c[2],
                php: {from: $c[3], to: ($c[4] | orNull), version: ($php | orNull)},
                database: $c[5], login: $c[6], asks: $asks, default_user: $c[7],
                needs: $needs, updates: $updates, source: $c[12], site: $c[13], license: $c[14]}')$'\n'
    done < <(_mp_catalog)
    jq -s '{apps: .}' <<< "$rows"
}

_mp_list() {
    parse_args "$@"
    local id app tagline
    if [[ "${ARG_json:-}" == "true" ]]; then _mp_json; return 0; fi
    echo -e "\n  ${BOLD}Marketplace${NC}  ${DIM}ready-made applications, installed and configured${NC}\n"
    while IFS='|' read -r id app _ _ _ _ _ _ _ _ _ _ _ _ _ tagline; do
        printf "    ${CYAN}%-15s${NC} %-18s ${DIM}%s${NC}\n" "$id" "$app" "$tagline"
    done < <(_mp_catalog)
    echo -e "\n  ${DIM}What one does and what it installs: ${NC}cipi marketplace show <id>${DIM} — then: ${NC}cipi marketplace install <id>\n"
}

_mp_needs_print() {   # <id> <php>
    local state need text
    _mp_packages   # here, not in the subshells below: read once
    while IFS='|' read -r state need; do
        [[ -n "$need" ]] || continue
        text=$(_mp_need_text "$need")
        if [[ "$state" == yes ]]; then
            echo -e "    ${GREEN}✓${NC} ${text%%|*}  ${DIM}already here${NC}"
        else
            echo -e "    ${YELLOW}+${NC} ${BOLD}${text%%|*}${NC}  ${DIM}to be installed — ${text#*|}${NC}"
        fi
    done < <(_mp_needs "$1" "$2")
}

_mp_db_text() {   # <id>
    case "$(_mp_f "$1" db)" in
        any)   echo "MySQL/MariaDB, PostgreSQL or SQLite" ;;
        mysql) echo "MySQL or MariaDB" ;;
        none)  if [[ "$1" == "grocy" ]]; then echo "a SQLite file of its own"; else echo "none"; fi ;;
    esac
}

_mp_show() {
    local id="${1:-}"; shift || true
    parse_args "$@"
    _mp_need_id "$id"
    if [[ "${ARG_json:-}" == "true" ]]; then _mp_json "$id" | jq '.apps[0]'; return 0; fi
    local php to login
    php=$(_mp_php_pick "$id"); to=$(_mp_f "$id" php_max)
    case "$(_mp_f "$id" login)" in
        email) login="an administrator, with the email you give and a password" ;;
        user)  login="an administrator (admin), with a password" ;;
        password) login="a password, with no username" ;;
        key)   login="an API key" ;;
        none)  if [[ "$id" == "roundcube" ]]; then login="each with their own mailbox: there is no administrator"; else login="none: anybody who opens the page uses it"; fi ;;
    esac
    echo -e "\n  ${BOLD}$(_mp_f "$id" name)${NC} — $(_mp_f "$id" tagline)\n"
    _mp_about "$id" | fold -s -w 84 | sed 's/^/  /'
    echo ""
    echo -e "  Site:       ${CYAN}$(_mp_f "$id" site)${NC}"
    echo -e "  Source:     ${CYAN}$(_mp_f "$id" source)${NC}  ${DIM}($(_mp_f "$id" license))${NC}"
    echo -e "  PHP:        ${CYAN}${php}${NC}  ${DIM}(it runs on $(_mp_f "$id" php_min)$([[ -n "$to" ]] && echo " to ${to}" || echo " or later"))${NC}"
    echo -e "  Database:   ${CYAN}$(_mp_db_text "$id")${NC}"
    echo -e "  Sign-in:    ${CYAN}${login}${NC}"
    echo -e "  Updates:    ${CYAN}$(_mp_updates "$id")${NC}"
    echo -e "  On this server:"
    _mp_needs_print "$id" "$php"
    echo -e "\n  ${DIM}Install:${NC} cipi marketplace install ${id} --domain=<domain>\n"
}

# ── Passwords and the applications ───────────────────────────

_mp_password_ok() {   # <password>
    [[ ${#1} -ge $MP_PASS_MIN && ${#1} -le 72 && ! "$1" =~ [^[:print:]] ]]
}

# The password of the account: from standard input, from the flag, typed, or
# generated. In MP_PASS; MP_PASS_MADE says whether Cipi made it.
_mp_password_read() {
    MP_PASS="" MP_PASS_MADE=false
    if [[ -n "${ARG_admin_password_stdin+x}" ]]; then
        [[ -z "${ARG_admin_password+x}" ]] || { error "--admin-password= and --admin-password-stdin exclude each other"; return 1; }
        IFS= read -r MP_PASS || true
        MP_PASS="${MP_PASS%$'\r'}"
        [[ -n "$MP_PASS" ]] || { error "--admin-password-stdin: nothing on standard input"; return 1; }
    elif [[ -n "${ARG_admin_password+x}" ]]; then
        MP_PASS="$ARG_admin_password"
        [[ "$MP_PASS" != "true" ]] || { error "--admin-password needs a value, or --admin-password-stdin"; return 1; }
    fi
    if [[ -z "$MP_PASS" ]]; then
        MP_PASS=$(generate_password 20); MP_PASS_MADE=true
        return 0
    fi
    _mp_password_ok "$MP_PASS" || { error "The password: ${MP_PASS_MIN} to 72 characters, on one line"; return 1; }
}

# What every piece of PHP here starts with. It runs as the app's user, and what
# it has to know comes in on standard input: no password is ever an argument.
# shellcheck disable=SC2016
[[ -z "${MP_PHP_IN:-}" ]] && readonly MP_PHP_IN='
    error_reporting(E_ALL & ~E_DEPRECATED & ~E_USER_DEPRECATED);
    [$email, $login, $password, $person, $new, $host, $port, $name, $user, $pass, $url, $home, $imap, $smtp] = explode("\0", stream_get_contents(STDIN));
    $fail = function ($why) { fwrite(STDERR, trim((string) $why) . PHP_EOL); exit(1); };'
# …and inside a Laravel application.
# shellcheck disable=SC2016
[[ -z "${MP_LARAVEL_BOOT:-}" ]] && readonly MP_LARAVEL_BOOT='
    require "vendor/autoload.php";
    $app = require "bootstrap/app.php";
    $app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
    $run = function (string $command, array $with = []) use ($fail) {
        if (Illuminate\Support\Facades\Artisan::call($command, $with + ["--no-interaction" => true]) !== 0) { $fail(Illuminate\Support\Facades\Artisan::output()); }
    };'
# …and inside Grocy, with its tables brought up to its version.
# shellcheck disable=SC2016
[[ -z "${MP_GROCY_BOOT:-}" ]] && readonly MP_GROCY_BOOT='
    define("GROCY_IS_EMBEDDED_INSTALL", false); define("GROCY_DATAPATH", getcwd() . "/data");
    require "packages/autoload.php"; require GROCY_DATAPATH . "/config.php"; require "config-dist.php";
    Grocy\Services\DatabaseMigrationService::GetInstance()->MigrateDatabase();'

_mp_php_run() {   # <app> <directory> <code>
    local app="$1" php; php=$(app_get "$app" php)
    # shellcheck disable=SC2016
    printf '%s\0%s\0%s\0%s\0%s\0%s\0%s\0%s\0%s\0%s\0%s\0%s\0%s\0%s' "$MP_EMAIL" "$MP_LOGIN" "$MP_PASS" "$MP_PERSON" "${MP_NEW:-}" \
        "${MP_DB_HOST:-}" "${MP_DB_PORT:-}" "${MP_DB_NAME:-}" "${MP_DB_USER:-}" "${MP_DB_PASS:-}" "http://${MP_HOST:-}" "/home/${app}" "${MP_IMAP:-}" "${MP_SMTP:-}" \
        | app_sh "$app" 'export HOME="$1"; cd "$2" || exit 1; exec "$3" -d display_errors=stderr -d log_errors=0 -d max_input_vars=5000 -r "$4"' "/home/${app}" "$2" "/usr/bin/php${php}" "${MP_PHP_IN}$3"
}
_mp_laravel() { _mp_php_run "$1" "${MP_DIR:-/home/${1}/current}" "${MP_LARAVEL_BOOT}${2}"; }

# The administrator of each entry: made when it is not there, its password set
# when it is. So the installation and `cipi marketplace password` are one step.
# MP_DIR: where it is, when it is not in its place yet; MP_NEW: it was never used.
# shellcheck disable=SC2016
_mp_admin() {   # <id> <app>
    local app="$2"
    case "$1" in
        indiestats) _mp_laravel "$app" '
            $u = App\Models\User::query()->firstOrNew(["email" => $email]);
            if (! $u->exists) { $u->forceFill(["name" => $person, "role" => App\Enums\UserRole::Admin, "email_verified_at" => now()]); }
            $u->forceFill(["password" => $password])->save();' ;;
        checkin) _mp_laravel "$app" '
            if (! file_exists(Laravel\Passport\Passport::keyPath("oauth-private.key"))) { $run("passport:keys"); }
            $u = App\Models\User::query()->where("email", $email)->first();
            if ($u) { $u->forceFill(["password" => $password])->save(); }
            else { $run("checkin:admin", ["email" => $email, "--name" => $person, "--password" => $password]); }' ;;
        boogle) _mp_laravel "$app" '
            $u = App\Models\User::query()->firstOrNew(["email" => $email]);
            if (! $u->exists) { $u->forceFill(["name" => $person, "is_admin" => true]); }
            $u->forceFill(["password" => $password])->save();' ;;
        newsletter) _mp_laravel "$app" '
            $u = App\Models\User::query()->where("email", $email)->first();
            if ($u) { $u->forceFill(["password" => $password])->save(); }
            else { $run("newsletter:make-user", ["--email" => $email, "--name" => $person, "--password" => $password, "--role" => "Administrator"]); }' ;;
        hackly) _mp_laravel "$app" '
            $run("hackly:user", ["email" => $email, "--name" => $person, "--password" => $password]);' ;;
        bookstack) _mp_laravel "$app" '
            $u = BookStack\Users\Models\User::query()->where("email", $email)->first();
            if ($u) { $u->forceFill(["password" => Illuminate\Support\Facades\Hash::make($password)])->save(); }
            else { $run("bookstack:create-admin", ["--initial" => true, "--email" => $email, "--name" => $person, "--password" => $password]); }' ;;
        wordpress)
            printf '%s\0%s' "$MP_LOGIN" "$MP_PASS" | _mp_wp "$app" eval '
                [$login, $password] = explode("\0", stream_get_contents(STDIN));
                $u = get_user_by("login", $login);
                if (! $u) { WP_CLI::error("No WordPress user " . $login); }
                wp_set_password($password, $u->ID);' > /dev/null ;;
        flarum) _mp_php_run "$app" "/home/${app}/htdocs" '
            $site = require "site.php";
            $site->bootApp();
            $u = Flarum\User\User::query()->where("username", $login)->first() ?? $fail("No Flarum user " . $login);
            $u->changePassword($password); $u->save();' ;;
        freescout) MP_DIR="/home/${app}/htdocs" _mp_laravel "$app" '
            $u = App\User::query()->where("email", $email)->first();
            if ($u) { $u->password = Illuminate\Support\Facades\Hash::make($password); $u->save(); }
            else { $run("freescout:create-user", ["--role" => "admin", "--firstName" => $person, "--lastName" => "FreeScout", "--email" => $email, "--password" => $password]); }' ;;
        grocy) _mp_php_run "$app" "${MP_DIR:-/home/${app}/htdocs}" "${MP_GROCY_BOOT}"'
            $users = Grocy\Services\DatabaseService::GetInstance()->GetDbConnection()->users();
            $u = $users->where("username", $new ? "admin" : $login)->fetch() ?? $fail("No Grocy user " . $login);
            $u->update(["username" => $login, "password" => password_hash($password, PASSWORD_ARGON2ID)]);' ;;
        kanboard) _mp_php_run "$app" "${MP_DIR:-/home/${app}/htdocs}" '
            require "app/common.php";
            $u = $container["userModel"]->getByUsername($new ? "admin" : $login) ?: $fail("No Kanboard user " . $login);
            $with = ["id" => $u["id"], "username" => $login, "password" => $password] + ($new ? ["email" => $email, "name" => $person] : []);
            if (! $container["userModel"]->update($with)) { $fail("Kanboard did not save the user"); }' ;;
        kimai) _mp_php_run "$app" "/home/${app}/htdocs" '
            require "vendor/autoload.php";
            (new Symfony\Component\Dotenv\Dotenv())->bootEnv(".env");
            $console = new Symfony\Bundle\FrameworkBundle\Console\Application(new App\Kernel("prod", false));
            $console->setAutoExit(false);
            $run = function (array $with) use ($console) {
                $out = new Symfony\Component\Console\Output\BufferedOutput();
                $in = new Symfony\Component\Console\Input\ArrayInput($with); $in->setInteractive(false);
                return [$console->run($in, $out), $out->fetch()];
            };
            [$rc, $said] = $run(["command" => "kimai:user:password", "username" => $login, "password" => $password]);
            if ($rc !== 0) { [$rc, $more] = $run(["command" => "kimai:user:create", "username" => $login, "email" => $email, "role" => "ROLE_SUPER_ADMIN", "password" => $password]); $said .= $more; }
            if ($rc !== 0) { $fail($said); }' ;;
        matomo) _mp_php_run "$app" "/home/${app}/htdocs" "${MP_MATOMO_BOOT}"'
            $plugins->loadActivatedPlugins(); Piwik\Access::getInstance();
            Piwik\Access::doAsSuperUser(function () use ($login, $password, $fail) {
                if (! Piwik\Plugins\UsersManager\API::getInstance()->userExists($login)) { $fail("No Matomo user " . $login); }
                (new Piwik\Plugins\UsersManager\UserUpdater())->updateUserWithoutCurrentPassword($login, $password);
            });' ;;
        osticket) _mp_php_run "$app" "/home/${app}/htdocs" '
            $who = $email; $secret = $password; $end = $fail;
            require "main.inc.php";
            $u = Staff::lookup($who) ?: $end("No osTicket agent " . $who);
            $u->setPassword($secret, false);
            if (! $u->save()) { $end("osTicket did not save the agent"); }' ;;
        jirafeau) _mp_php_run "$app" "${MP_DIR:-/home/${app}/htdocs}" '
            umask(0027);
            define("JIRAFEAU_ROOT", getcwd() . "/"); define("JIRAFEAU_CFG", JIRAFEAU_ROOT . "lib/config.local.php");
            $_SERVER["HTTP_HOST"] = parse_url($url, PHP_URL_HOST);
            require "lib/settings.php"; require "lib/functions.php"; require "lib/lang.php";
            if ($new) { $cfg = ["web_root" => $url . "/", "var_root" => $home . "/shared/files/", "title" => "Jirafeau", "organisation" => parse_url($url, PHP_URL_HOST), "installation_done" => true] + $cfg; }
            $cfg["admin_password"] = hash("sha256", $password); $cfg["upload_password"] = [$password];
            jirafeau_export_cfg($cfg);
            $done = jirafeau_check_var_dir($cfg["var_root"]);
            if ($done["has_error"]) { $fail(strip_tags($done["why"])); }' ;;
        mediawiki) _mp_quiet _mp_php_run "$app" "/home/${app}/htdocs" '
            $with = ["changePassword", "--user", $login, "--password", $password];'"$MP_WIKI_RUN" ;;
        moodle) _mp_quiet _mp_php_run "$app" "/home/${app}/htdocs" '
            $argv = $_SERVER["argv"] = ["reset_password.php", "--username=" . $login, "--password=" . $password, "--ignore-password-policy"]; $argc = $_SERVER["argc"] = count($argv);
            require "admin/cli/reset_password.php";' ;;
        phpmyfaq) _mp_php_run "$app" "/home/${app}/htdocs" "$MP_FAQ_BOOT"'
            $u = new phpMyFAQ\User($faq);
            if (! $u->getUserByLogin($login, false)) { $fail("No phpMyFAQ user " . $login); }
            if (! $u->changePassword($password)) { $fail($u->error()); }' ;;
        phpservermon) _mp_php_run "$app" "/home/${app}/htdocs" "$MP_PSM_BOOT"'
            $u = $db->selectRow(PSM_DB_PREFIX . "users", ["user_name" => $login], ["user_id"]) ?: $fail("No PHP Server Monitor user " . $login);
            $router->getService("user")->changePassword($u["user_id"], $password);' ;;
        # One key is Cipi's, by its name: the ones people make are left alone.
        shlink) _mp_php_run "$app" "/home/${app}/htdocs" '
            $keys = (require "config/container.php")->get(Shlinkio\Shlink\Rest\Service\ApiKeyService::class);
            try { $keys->deleteByName("Cipi"); } catch (Shlinkio\Shlink\Rest\Exception\ApiKeyNotFoundException) { }
            $keys->create(Shlinkio\Shlink\Rest\ApiKey\Model\ApiKeyMeta::fromParams(key: $password, name: "Cipi"));' ;;
        tinyfilemanager) _mp_php_run "$app" "${MP_DIR:-/home/${app}/htdocs}" '
            umask(0027);
            $line = "\$auth_users = [" . var_export($login, true) . " => " . var_export(password_hash($password, PASSWORD_DEFAULT), true) . "];";
            $c = $new ? implode(PHP_EOL, ["<?php", "// Written by Cipi (cipi marketplace). An update keeps this file; every setting is at the top of index.php.", $line, "\$readonly_users = [];",
                "\$root_path = " . var_export($home . "/shared/files", true) . ";", "\$path_display_mode = \"relative\";", "// Google and Microsoft would be sent the address of the file.", "\$online_viewer = false;", ""])
                : preg_replace_callback("/^\\\$auth_users = .*$/m", fn () => $line, (string) file_get_contents("config.php"), 1, $n);
            if (! $c || (! $new && ! $n) || ! file_put_contents("config.php", $c)) { $fail("config.php has no \$auth_users line to change"); }' ;;
        snipeit) _mp_laravel "$app" '
            if (! file_exists(storage_path("oauth-private.key"))) { $run("passport:install"); }
            $u = App\Models\User::query()->where("username", $login)->first() ?? new App\Models\User;
            if (! $u->exists) {
                $u->first_name = $person; $u->last_name = "Snipe-IT"; $u->username = $login; $u->email = $email;
                $u->activated = 1; $u->permissions = json_encode(["superuser" => 1]);
            }
            $u->password = bcrypt($password);
            if (! $u->save()) { $fail(implode(PHP_EOL, $u->getErrors()->all())); }
            if (! App\Models\Setting::query()->exists()) {
                $s = new App\Models\Setting;
                foreach (["site_name" => "Snipe-IT", "alert_email" => $email, "alerts_enabled" => 1, "pwd_secure_min" => 10, "brand" => 1, "locale" => "en-US", "default_currency" => "EUR",
                    "created_by" => $u->id, "email_domain" => substr(strrchr($email, "@"), 1), "email_format" => "filastname", "next_auto_tag_base" => 1, "auto_increment_assets" => 0, "zerofill_count" => 0, "full_multiple_companies_support" => 0,
                    "link_light_color" => "#296282", "link_dark_color" => "#296282", "nav_link_color" => "#FFFFFF"] as $k => $v) { $s->$k = $v; }
                if (! $s->save()) { $fail(implode(PHP_EOL, $s->getErrors()->all())); }
            }' ;;
        snappymail) _mp_php_run "$app" "/home/${app}/htdocs" '
            $_ENV["SNAPPYMAIL_INCLUDE_AS_API"] = true;
            require "index.php";
            $config = RainLoop\Api::Config();
            $config->Set("security", "admin_login", $login);
            $config->SetPassword(new SnappyMail\SensitiveString($password));
            if (! $config->Save()) { fwrite(STDERR, "The configuration could not be written" . PHP_EOL); exit(1); }
            @unlink(APP_PRIVATE_DATA . "admin_password.txt");' ;;
        phpmyadmin)
            local hash; hash=$(printf '%s\n' "$MP_PASS" | openssl passwd -apr1 -stdin) || return 1
            _basicauth_write_hash "$app" "$MP_LOGIN" "$hash" || return 1
            if [[ "$(app_get "$app" basic_auth)" != "true" ]]; then
                app_set "$app" basic_auth "true"
                _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
            fi
            reload_nginx ;;
        *) return 1 ;;
    esac
}

# ── Apps of a public repository ──────────────────────────────

# What an entry's .env has beyond what every Laravel app gets, before the
# first deploy.
_mp_env() {   # <id> <app>
    local app="$2" env="/home/${2}/shared/.env" line
    local -a more=()
    case "$1" in
        indiestats) more=('APP_NAME=IndieStats') ;;
        checkin)    more=('APP_NAME=Checkin' 'SESSION_ENCRYPT=true' 'CHECKIN_REGISTRATION=false' 'CHECKIN_REQUIRE_SECOND_FACTOR=admins') ;;
        boogle)     more=('APP_NAME=Boogle') ;;
        newsletter) more=('APP_NAME=Newsletter') ;;
        hackly)     more=('APP_NAME=Hackly' 'SANCTUM_TOKEN_PREFIX=hk_' 'HACKLY_JOB_TIMEOUT=960' 'DB_QUEUE_RETRY_AFTER=1020' 'REDIS_QUEUE_RETRY_AFTER=1020') ;;
        # No worker: what it queues is a few emails, and it has no table for jobs.
        snipeit)    more=('APP_NAME=Snipe-IT' "APP_URL=http://${MP_HOST}" 'QUEUE_CONNECTION=sync' 'CACHE_DRIVER=file' 'SESSION_DRIVER=file' 'APP_LOCALE=en-US' 'PRIVATE_FILESYSTEM_DISK=local' 'PUBLIC_FILESYSTEM_DISK=local_public' 'DB_DUMP_PATH=/usr/bin' "MAIL_FROM_ADDR=noreply@${MP_HOST}" 'MAIL_FROM_NAME=Snipe-IT' "MAIL_REPLYTO_ADDR=noreply@${MP_HOST}" 'MAIL_REPLYTO_NAME=Snipe-IT') ;;
        # BookStack writes APP_URL into every link: http until there is a certificate.
        bookstack)  more=('APP_NAME=BookStack' "APP_URL=http://${MP_HOST}" 'STORAGE_TYPE=local_secure') ;;
    esac
    for line in "${more[@]}"; do
        _env_set_or_add "$env" "${line%%=*}" "${line#*=}" || return 1
    done
}

# What a step prints is shown only when it fails: the advice those commands end
# with is for who runs them by hand, and here the next step does it.
_mp_quiet() {   # <command> [args…]
    local out
    out=$("$@" 2>&1 < /dev/null) && return 0
    printf '%s\n' "$out" >&2
    return 1
}

# ── install ──────────────────────────────────────────────────

_mp_line() { echo -e "  $(printf '%-11s' "$1") ${CYAN}$2${NC}${3:+  ${DIM}$3${NC}}"; }

# Where the application answers: https once there is a certificate, or for one
# that has its address written as https from the start.
_mp_who() { case "$1" in password) echo "Password" ;; key) echo "API key" ;; *) echo "Administrator" ;; esac; }
_mp_url() {   # <app>
    local scheme="http"
    if [[ -n "$(app_tls_files "$1" 2>/dev/null || true)" ]]; then scheme="https"; fi
    printf '%s://%s' "$scheme" "$(domain_url_host "$(app_get "$1" domain)")"
}

_mp_plan() {   # <id> <app> <domain> <php>
    local id="$1" app="$2" domain="$3" php="$4" db
    echo -e "\n  ${BOLD}$(_mp_f "$id" name)${NC} — $(_mp_f "$id" tagline)\n"
    _mp_about "$id" | fold -s -w 84 | sed 's/^/  /'
    echo ""
    _mp_line "App:" "$app" "$domain"
    case "$(_mp_f "$id" kind)" in
        app)     _mp_line "Code:" "$(_mp_f "$id" source)" "public repository, branch $(_mp_f "$id" branch), $(_mp_f "$id" license)" ;;
        files)   _mp_line "Code:" "~/htdocs" "the current release from $(_mp_f "$id" site), $(_mp_f "$id" license)" ;;
    esac
    if [[ "$(_mp_f "$id" db)" == "none" ]]; then db=$(_mp_db_text "$id")
    elif [[ -n "${ARG_db_host+x}" ]]; then db="${ARG_db_host:-elsewhere}"
    elif [[ "${ARG_sqlite:-}" == "true" ]]; then db="SQLite"
    elif [[ "$MP_DB_HERE" == true ]]; then db="a new one on this server"
    elif [[ -t 0 ]]; then db="asked next: this server has none"
    else db="SQLite"; fi
    _mp_line "Database:" "$db"
    case "$(_mp_f "$id" login)" in
        email) _mp_line "Sign-in:" "$MP_EMAIL" "$([[ "$MP_PASS_MADE" == true ]] && echo "with a password Cipi makes, shown at the end" || echo "with the password you gave")" ;;
        user)  _mp_line "Sign-in:" "$MP_LOGIN" "$([[ "$MP_PASS_MADE" == true ]] && echo "with a password Cipi makes, shown at the end" || echo "with the password you gave")" ;;
        password) _mp_line "Sign-in:" "a password" "$([[ "$MP_PASS_MADE" == true ]] && echo "Cipi makes it, shown at the end" || echo "the one you gave")" ;;
        key)   _mp_line "Sign-in:" "an API key" "$([[ "$MP_PASS_MADE" == true ]] && echo "Cipi makes it, shown at the end" || echo "the one you gave")" ;;
        none)  if [[ -n "$MP_IMAP" ]]; then _mp_line "Sign-in:" "each with their own mailbox" "read from ${MP_IMAP}, sent through ${MP_SMTP}"; else _mp_line "Sign-in:" "none" "anybody who opens the page uses it"; fi ;;
    esac
    echo -e "  On this server:"
    _mp_needs_print "$id" "$php"
    echo ""
}

# What an entry keeps between releases and expects to find.
_mp_folders() {   # <id> <app>
    local d shared="/home/${2}/shared/storage"
    case "$1" in
        bookstack) for d in images files; do app_mkdir "$2" "${shared}/uploads/${d}" || return 1; done ;;
        snipeit)
            for d in accessories assets audits companies components consumables departments eula-pdfs imports licenses locations maintenances models signatures suppliers users; do
                app_mkdir "$2" "${shared}/private_uploads/${d}" || return 1
            done
            app_mkdir "$2" "${shared}/app/backups" ;;
    esac
}

# What an entry asks beyond its domain: the names of the flags.
_mp_asks() {   # <id>
    case "$(_mp_f "$1" login)" in email) echo "admin_email" ;; user) echo "admin_user" ;; esac
    case "$1" in
        flarum|kanboard|kimai|matomo|moodle|phpmyfaq|phpservermon|snipeit|wordpress) echo "admin_email" ;;
        roundcube) printf '%s\n' imap_host smtp_host ;;
    esac
}

# What stopped after the app was made: the app stays, to be looked at.
_mp_stopped() {   # <app> <what> [<how to go on>]
    echo ""
    error "$(_mp_f "$MP_ID" name): $2"
    echo "  The app '$1' is there, and not finished. The lines above say why." >&2
    [[ -z "${3:-}" ]] || echo "  To go on:       $3" >&2
    # A database linked to a custom app outlives it.
    local again="cipi app delete $1"
    if [[ "${MP_DB_HERE:-false}" == true && "$(_mp_f "$MP_ID" kind)" == "files" ]]; then again+=", cipi db delete $1"; fi
    echo "  To start over:  ${again} — then the installation again" >&2
    log_action "MARKETPLACE STOPPED: ${MP_ID} app=$1 at=$2"
    exit 1
}

# app create starts the workers, and there is no code yet: Supervisor would use
# its five attempts up while the first deploy runs, and may give up on them as
# it ends. Stopped here; the deploy starts them on the release it made.
_mp_workers_wait() {   # <app>
    local program
    while read -r program; do
        supervisorctl stop "${program}:*" >/dev/null 2>&1 || true
    done < <(sed -n 's/^\[program:\(.*\)\]$/\1/p' "${CIPI_SUPERVISOR_CONF_DIR:-/etc/supervisor/conf.d}/${1}.conf" 2>/dev/null || true)
}

# The application, asked the way nginx is: 2xx, 3xx, or 401 where nginx asks for a password.
_mp_answers() {   # <app> <page>
    local code n host; host=$(domain_url_host "$(app_get "$1" domain)")
    MP_CODE=""
    for n in 1 2 3 4 5; do
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 -H "Host: ${host}" "http://${MP_CONNECT}${2}" 2>/dev/null) || code="000"
        MP_CODE="$code"
        [[ "$code" =~ ^[23][0-9][0-9]$ || "$code" == "401" ]] && return 0
        sleep 2
    done
    return 1
}

_mp_domain_points_here() {   # <domain>
    local ip here; here=$(server_ip 2>/dev/null || true)
    ip=$(getent ahostsv4 "$1" 2>/dev/null | awk 'NR == 1 { print $1 }' || true)
    [[ -n "$ip" && "$ip" == "$here" ]]
}

# The flags `cipi app create` reads that an entry decides, whatever was given.
_mp_clear_flags() {
    local v
    for v in custom octane node framework wordpress symfony rust go worker scheduler repository branch public \
             env docroot build start output node_build shared_dirs php_entry switch db no_db no_queue no_scheduler ssr go_main; do
        unset "ARG_${v}"
    done
}

_mp_install() {
    local id="${1:-}"; shift || true
    parse_args "$@"
    [[ -n "$id" && "$id" != --* ]] || { error "Usage: cipi marketplace install <id> --domain=<domain> [--user=] [--admin-email=] [--ssl] [--yes]"; exit 1; }
    _mp_need_id "$id"
    [[ "${ARG_ssl:-}" != "false" ]] || unset ARG_ssl
    marketplace_install_run "$id"
}

marketplace_install_run() {   # <id>, and the flags in ARG_*
    local id="$1" app domain php kind login name need state tmp="" ssl="${ARG_ssl:-}" min max asks
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/app.sh"
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/db.sh"
    name=$(_mp_f "$id" name); kind=$(_mp_f "$id" kind); login=$(_mp_f "$id" login)
    asks=" $(_mp_asks "$id" | paste -sd' ') "
    app="${ARG_user:-}"; domain="${ARG_domain:-}"
    [[ "$app" != "true" ]] || app=""

    # The password is the first line of standard input, the database's the next.
    MP_EMAIL="" MP_LOGIN="" MP_PERSON="Administrator" MP_PASS="" MP_PASS_MADE=false
    [[ "$login" == "none" ]] || _mp_password_read || exit 1

    [[ -n "$app" ]] || { if [[ -t 0 ]]; then read_input "App username (lowercase, min 3 chars)" "$(_mp_f "$id" user)" app; else app=$(_mp_f "$id" user); fi; }
    validate_username "$app" || { error "Invalid username '${app}'"; exit 1; }
    if app_exists "$app" || id "$app" &>/dev/null; then error "App '${app}' already exists: another name with --user="; exit 1; fi
    [[ -n "$domain" && "$domain" != "true" ]] || { [[ -t 0 ]] || { error "--domain= is needed: the address ${name} answers on"; exit 1; }; read_input "Domain" "" domain; }
    validate_domain "$domain" || { error "Invalid domain '${domain}'"; exit 1; }
    domain_is_used_by_other_app "$domain" && { error "Domain '${domain}' is already used by app '${DOMAIN_USED_BY_APP}'"; exit 1; }
    domain_is_used_by_panel "$domain" && { error "Domain '${domain}' is used by ${DOMAIN_USED_BY_PANEL}: the panel has a domain of its own"; exit 1; }
    MP_HOST="$domain"

    MP_EMAIL="${ARG_admin_email:-}"; [[ "$MP_EMAIL" != "true" ]] || MP_EMAIL=""
    MP_LOGIN="${ARG_admin_user:-}"; [[ "$MP_LOGIN" != "true" ]] || MP_LOGIN=""
    if [[ -t 0 ]]; then
        if [[ -z "$MP_EMAIL" ]] && [[ "$asks" == *" admin_email "* ]]; then read_input "Administrator's email" "admin@${domain}" MP_EMAIL; fi
        if [[ -z "$MP_LOGIN" && "$login" == "user" ]]; then read_input "Administrator's username" "admin" MP_LOGIN; fi
    fi
    MP_EMAIL="${MP_EMAIL:-admin@${domain}}"; MP_EMAIL="${MP_EMAIL,,}"; MP_LOGIN="${MP_LOGIN:-admin}"
    [[ ${#MP_EMAIL} -le 190 && "$MP_EMAIL" =~ ^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)+$ ]] || { error "Invalid email '${MP_EMAIL}'"; exit 1; }
    [[ "$MP_LOGIN" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{2,39}$ ]] || { error "Invalid username '${MP_LOGIN}' for the administrator: 3 to 40 letters, digits, dots, dashes, underscores"; exit 1; }

    MP_IMAP="" MP_SMTP=""
    if [[ "$asks" == *" imap_host "* ]]; then
        [[ "${ARG_imap_host:-true}" != "true" ]] || { [[ -t 0 ]] || { error "--imap-host= is needed: the server ${name} reads the mail from (host, or host:port)"; exit 1; }; read_input "IMAP server (host, or host:port)" "" ARG_imap_host; }
        if [[ "${ARG_smtp_host:-true}" == "true" ]]; then ARG_smtp_host="${ARG_imap_host%%:*}"; [[ ! -t 0 ]] || read_input "SMTP server (host, or host:port)" "$ARG_smtp_host" ARG_smtp_host; fi
        for need in "$ARG_imap_host" "$ARG_smtp_host"; do
            [[ "$need" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?(:[1-9][0-9]{0,4})?$ ]] || { error "Invalid mail server '${need}': a host, or host:port"; exit 1; }
        done
        MP_IMAP=$(_mp_mail_url "$ARG_imap_host" 993 143); MP_SMTP=$(_mp_mail_url "$ARG_smtp_host" 587 "25 587")
    fi

    min=$(_mp_f "$id" php_min); max=$(_mp_f "$id" php_max)
    php="${ARG_php:-}"; [[ "$php" != "true" ]] || php=""
    if [[ -n "$php" ]]; then
        validate_php_version "$php" || { error "Invalid PHP version. Use: 8.3 8.4 8.5 8.6"; exit 1; }
        _mp_php_in_range "$php" "$min" "$max" || { error "${name} runs on PHP ${min}$([[ -n "$max" ]] && echo " to ${max}" || echo " or later"), not on ${php}"; exit 1; }
    else
        php=$(_mp_php_pick "$id")
        [[ -n "$php" ]] || { error "${name} runs on no PHP Cipi installs"; exit 1; }
    fi

    # Its database: a new one on this server, one elsewhere, or a file.
    MP_DB_HERE=false MP_DB_ONLY=""
    db_ensure_engine_state
    if [[ "$(_mp_f "$id" db)" == "mysql" ]]; then
        MP_DB_ONLY="$name"
        if [[ -n "${ARG_engine:-}" && "$(db_normalize_engine "$ARG_engine" 2>/dev/null || true)" != "mariadb" ]]; then
            error "${name} runs on MySQL or MariaDB only — --engine=mariadb, or leave it out"; exit 1
        fi
        [[ "${ARG_sqlite:-}" != "true" ]] || { error "${name} runs on MySQL or MariaDB, not on SQLite: --db-host= for one elsewhere"; exit 1; }
        if [[ -z "${ARG_db_host+x}" ]]; then
            if db_engine_is_installed mariadb; then
                MP_DB_HERE=true; ARG_engine="mariadb"
            elif [[ -t 0 ]]; then
                info "${name} needs MySQL or MariaDB, and this server has none: give the one elsewhere"
                ARG_db_host=""
            else
                error "No MySQL or MariaDB on this machine, and ${name} needs one."
                echo "  One elsewhere: --db-host= --db-name= --db-user= --db-password-stdin   ·   one here: cipi db install mariadb"
                exit 1
            fi
        fi
    elif [[ "$(_mp_f "$id" db)" == "any" ]] && { db_engine_is_installed mariadb || db_engine_is_installed pgsql; }; then
        MP_DB_HERE=true
    fi

    _mp_packages
    _mp_plan "$id" "$app" "$domain" "$php"
    local -a missing=()
    while IFS='|' read -r state need; do [[ "$state" != "no" ]] || missing+=("$need"); done < <(_mp_needs "$id" "$php")
    if [[ "${ARG_yes:-}" != "true" ]]; then
        if [[ -t 0 ]]; then
            confirm_yes "Install ${name}?" || { info "Nothing was changed"; exit 0; }
        elif [[ ${#missing[@]} -gt 0 ]]; then
            error "What is marked + above would be installed on this server: --yes to go on"
            exit 1
        fi
    fi

    # What can fail without an app being there comes first.
    if [[ "$kind" == "files" ]]; then
        tmp=$(mktemp -d); chmod 700 "$tmp"
        _mp_fetch "$id" "$tmp" "$php" || { rm -rf "$tmp"; exit 1; }
    fi
    for need in "${missing[@]}"; do
        step "$(_mp_need_text "$need" | cut -d'|' -f1)..."
        _mp_need_install "$need" || { [[ -z "$tmp" ]] || rm -rf "$tmp"; error "$(_mp_need_text "$need" | cut -d'|' -f1) could not be installed — ${name} was not started"; exit 1; }
    done

    # The app, with the flags of its entry.
    _mp_clear_flags
    MP_ID="$id"
    ARG_user="$app" ARG_domain="$domain" ARG_php="$php" ARG_env="production"
    if [[ -n "$(_mp_f "$id" branch)" ]]; then ARG_branch=$(_mp_f "$id" branch); fi
    case "$kind" in
        app)   ARG_repository=$(_mp_f "$id" source); ARG_public="true"; ARG_node_build=$(_mp_f "$id" build)
               [[ "$id" != "snipeit" ]] || ARG_shared_dirs="public/uploads" ;;
        files) ARG_custom="true"; ARG_repository=""; ARG_docroot=$(_mp_docroot "$id")
               if [[ "$MP_DB_HERE" == true ]]; then ARG_db="$app"; elif [[ -z "$MP_DB_ONLY" ]]; then ARG_no_db="true"; fi ;;
    esac
    app_create
    app_set "$app" marketplace "$id"
    case "$login" in email) app_set "$app" marketplace_login "$MP_EMAIL" ;; user) app_set "$app" marketplace_login "$MP_LOGIN" ;; esac

    echo ""
    info "${name}: the application"
    if [[ "$kind" == "files" ]]; then
        [[ "$(_mp_f "$id" db)" == "none" ]] || _mp_db_vars "$app"
        _mp_vhost "$id" "$app"
        _mp_files_"$id" "$app" "$php" new || { rm -rf "$tmp"; _mp_stopped "$app" "its files could not be set up"; }
        rm -rf "$tmp"
    else
        _mp_env "$id" "$app" || _mp_stopped "$app" "its .env could not be written"
        _mp_folders "$id" "$app" || _mp_stopped "$app" "its folders could not be made"
        # Where a worker or an interface needs the newer Node Cipi just installed.
        if [[ " $(_mp_f "$id" needs) " == *" node "* ]] && ! { [[ "$(_mp_node_major)" =~ ^[0-9]+$ ]] && (( $(_mp_node_major) >= MP_NODE_MAJOR )); }; then
            app_set "$app" node_version "$MP_NODE_MAJOR"; _sync_node_build_script "$app"
        fi
        _mp_workers_wait "$app"
        "$CIPI_BIN" deploy "$app" < /dev/null \
            || _mp_stopped "$app" "the first deploy did not finish" "cipi deploy ${app} — then cipi marketplace password ${app}"
    fi
    if [[ "$login" != "none" ]]; then
        step "$(_mp_who "$login")..."
        _mp_admin "$id" "$app" || _mp_stopped "$app" "the administrator could not be made" "cipi marketplace password ${app}"
        success "$(_mp_who "$login")"
    fi
    if [[ "$id" == "wordpress" ]]; then _mp_cache_wordpress "$app"; fi

    # The certificate: asked for, or offered when the domain is already here.
    if [[ "$ssl" != "true" && -t 0 && "${ARG_yes:-}" != "true" ]] && _mp_domain_points_here "$domain"; then
        confirm_yes "${domain} points here: install its certificate now?" && ssl="true"
    fi
    local ssl_failed=false
    if [[ "$ssl" == "true" ]]; then
        "$CIPI_BIN" ssl install "$app" < /dev/null || { ssl_failed=true; warn "No certificate yet — once ${domain} points here: cipi ssl install ${app}"; }
    fi

    _mp_summary "$id" "$app" "$ssl_failed"
    log_action "MARKETPLACE INSTALLED: ${id} app=${app} domain=${domain} php=${php}"
}

# The end of an installation. "Address", "Username" and "Password" are read by
# the panel API: the words stay.
_mp_summary() {   # <id> <app> <certificate failed>
    local id="$1" app="$2" url page login name; url=$(_mp_url "$app"); page=$(_mp_f "$id" page); login=$(_mp_f "$id" login); name=$(_mp_f "$id" name)
    _mp_answers "$app" "$page" || warn "${name} answered ${MP_CODE} on ${page}: cipi app logs ${app} says why"
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  ${GREEN}${BOLD}${name} IS INSTALLED: ${app}${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    [[ "$page" != "/" && "$login" != "key" ]] || page=""
    _mp_line "Address:" "${url}${page}"
    case "$login" in
        email) _mp_line "Username:" "$MP_EMAIL"; _mp_line "Password:" "$MP_PASS" ;;
        user)  _mp_line "Username:" "$MP_LOGIN"; _mp_line "Password:" "$MP_PASS" ;;
        password) _mp_line "Password:" "$MP_PASS" ;;
        key)   _mp_line "API key:" "$MP_PASS" ;;
    esac
    [[ "$login" == "none" ]] || echo -e "  ${DIM}Shown only now. A new one: ${NC}cipi marketplace password ${app}"
    echo ""
    _mp_notes "$id" "$app"
    _mp_line "Updates:" "$(_mp_updates "$id" "$app")"
    if [[ "$url" == http://* ]]; then
        echo -e "  ${YELLOW}No certificate yet${NC} — once the domain points to this server: ${BOLD}cipi ssl install ${app}${NC}"
        [[ "$3" == true || "$id" != "checkin" ]] || echo -e "  ${DIM}Checkin needs it before the first application signs in through it.${NC}"
    fi
    echo -e "  ${DIM}The SSH and database logins of the app are further up: they are shown only once too.${NC}"
    echo ""
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/link.sh"
    if [[ -n "${APP_CREATE_DB_PASS:-}" ]]; then link_offer app "$app" "${APP_CREATE_SSH_PASS:-}" "$app" mariadb "$APP_CREATE_DB_PASS"
    else link_offer app "$app" "${APP_CREATE_SSH_PASS:-}"; fi
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
}

# What is still the operator's, in a line or two.
_mp_notes() {   # <id> <app>
    case "$1" in
        checkin|boogle|newsletter|hackly|bookstack|snipeit)
            _mp_line "Mail:" "not set: messages go to the log" "MAIL_* in cipi app env $2" ;;&
        checkin) echo -e "  ${DIM}An administrator adds a passkey or an authenticator at the first sign-in.${NC}" ;;
        flarum)    _mp_line "Mail:" "not set: messages go to the log" "in Administration, Email" ;;
        kanboard)  _mp_line "Mail:" "not set" "MAIL_* in ~/htdocs/config.php: config.default.php has them all" ;;
        kimai)     _mp_line "Mail:" "not set" "MAILER_URL and MAILER_FROM in ~/htdocs/.env" ;;
        matomo)    _mp_line "Mail:" "not set" "in Administration, General settings"; echo -e "  ${DIM}The first website is this address: add yours in Administration, Websites.${NC}" ;;
        freescout) echo -e "  ${DIM}Connect the first mailbox in Manage, Mailboxes.${NC}" ;;
        osticket)  echo -e "  ${DIM}People open tickets at ${NC}$(_mp_url "$2")${DIM}. Connect the mailbox in Admin Panel, Emails.${NC}" ;;
        roundcube) _mp_line "Mail:" "${MP_IMAP}  ${MP_SMTP}" "in ~/htdocs/config/config.inc.php" ;;
        jirafeau)  echo -e "  ${DIM}The password is for sending files, and for ${NC}$(_mp_url "$2")/admin.php" ;;
        mediawiki) echo -e "  ${DIM}Everybody reads, accounts write: \$wgGroupPermissions in ~/htdocs/LocalSettings.php. New accounts: Special:CreateAccount.${NC}" ;;
        moodle)    _mp_line "Mail:" "not set" "in Site administration, Server, Email" ;;
        phpservermon) _mp_line "Mail:" "not set" "in Config, Email — or Telegram, Discord, Pushover, a webhook" ;;
        phpmyfaq)  echo -e "  ${DIM}People read at ${NC}$(_mp_url "$2")" ;;
        privatebin) echo -e "  ${DIM}Browsers encrypt on secure pages only: without a certificate nothing can be written.${NC}" ;;
        shlink)    _mp_line "Use it from:" "https://app.getshlink.org" "or: cd ~/htdocs && php bin/cli short-url:create"; _mp_line "Places:" "not set" "GEOLITE_LICENSE_KEY in ~/htdocs/config/params/generated_config.php" ;;
        tinyfilemanager) _mp_line "Its files:" "/home/${2}/shared/files" ;;
        phpmyadmin)
            echo -e "  ${DIM}After that password phpMyAdmin asks for a database user: this app's own is ${NC}${MP_DB_USER:-$2}${DIM}, with the password printed above; for another database, its user.${NC}" ;;
        snappymail)
            echo -e "  ${DIM}In Domains, give the IMAP and SMTP servers of your mail. People then sign in at ${NC}$(_mp_url "$2")${DIM} with their mailbox.${NC}" ;;
    esac
}

# After the first certificate (lib/ssl.sh): these keep their own address in
# their settings, and were installed before there was one.
marketplace_https() {   # <app>
    local app="$1" id host home="/home/${1}" php file code done=""
    id=$(app_get "$app" marketplace); host=$(domain_url_host "$(app_get "$app" domain)"); php="/usr/bin/php$(app_get "$app" php)"
    case "$id" in
        flarum)
            app_as "$app" grep -qF "http://${host}'" "${home}/htdocs/config.php" < /dev/null 2>/dev/null || return 0
            app_sed "$app" "${home}/htdocs/config.php" "s|'http://${host}'|'https://${host}'|" && _mp_run "$app" "${home}/htdocs" "$php" flarum cache:clear && done=1 ;;
        freescout)
            app_as "$app" grep -qF "APP_URL=\"http://${host}\"" "${home}/htdocs/.env" < /dev/null 2>/dev/null || return 0
            app_sed "$app" "${home}/htdocs/.env" "s|^APP_URL=\"http://|APP_URL=\"https://|" && _mp_run "$app" "${home}/htdocs" "$php" artisan freescout:clear-cache && done=1 ;;
        kimai)
            app_as "$app" grep -qxF "DEFAULT_URI=http://${host}" "${home}/htdocs/.env" < /dev/null 2>/dev/null || return 0
            app_sed "$app" "${home}/htdocs/.env" "s|^DEFAULT_URI=http://|DEFAULT_URI=https://|" && done=1 ;;
        osticket|phpmyfaq)
            MP_EMAIL="" MP_LOGIN="" MP_PASS="" MP_PERSON="" MP_HOST="$host"
            # shellcheck disable=SC2016
            if [[ "$id" == "osticket" ]]; then code='
                $from = $url . "/";
                require "main.inc.php"; $core = new Config("core");
                if (str_starts_with((string) $core->get("helpdesk_url"), $from)) { $core->update("helpdesk_url", "https" . substr($core->get("helpdesk_url"), 4)); }'
            else code="$MP_FAQ_BOOT"'
                if ($faq->get("main.referenceURL") === $url . "/") { $faq->update(["main.referenceURL" => "https" . substr($url, 4) . "/"]); }'
            fi
            _mp_quiet _mp_php_run "$app" "${home}/htdocs" "$code" && done=1 ;;
        jirafeau|mediawiki|moodle|phpservermon)
            case "$id" in jirafeau) file="lib/config.local.php" ;; mediawiki) file="LocalSettings.php" ;; *) file="config.php" ;; esac
            app_as "$app" grep -qE "['\"]http://${host//./\\.}/?['\"]" "${home}/htdocs/${file}" < /dev/null 2>/dev/null || return 0
            app_sed "$app" "${home}/htdocs/${file}" "s|\(['\"]\)http://${host}\(/\{0,1\}['\"]\)|\1https://${host}\2|" && done=1
            if [[ -n "$done" && "$id" == "moodle" ]]; then _mp_run "$app" "${home}/htdocs" "$php" -d max_input_vars=5000 admin/cli/purge_caches.php || done=""; fi ;;
        shlink)
            app_as "$app" grep -q "'IS_HTTPS_ENABLED' => false" "${home}/htdocs/config/params/generated_config.php" < /dev/null 2>/dev/null || return 0
            app_sed "$app" "${home}/htdocs/config/params/generated_config.php" "s|'IS_HTTPS_ENABLED' => false|'IS_HTTPS_ENABLED' => true|" \
                && app_sh "$app" 'rm -f "$1"/htdocs/data/cache/app_config.php' "$home" < /dev/null && done=1 ;;
        wordpress)
            command -v wp >/dev/null 2>&1 || return 0
            [[ "$(_mp_wp "$app" option get home < /dev/null 2>/dev/null || true)" == "http://${host}" ]] || return 0
            _mp_wp "$app" search-replace "http://${host}" "https://${host}" --all-tables-with-prefix --skip-columns=guid --quiet < /dev/null \
                && _mp_wp "$app" cache flush --quiet < /dev/null && done=1 ;;
        *) return 0 ;;
    esac
    if [[ -n "$done" ]]; then success "$(_mp_f "$id" name) writes its links with https://${host}"
    else warn "$(_mp_f "$id" name) still has http:// in its settings: its address is among them"; fi
}

# ── password, update ─────────────────────────────────────────

_mp_app_id() {   # <app> → the entry it came from, or the end of the command
    local app="${1:-}"
    [[ -n "$app" && "$app" != --* ]] || { error "Usage: cipi marketplace password|update <app>"; exit 1; }
    app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    MP_ID=$(app_get "$app" marketplace)
    [[ -n "$MP_ID" && -n "$(_mp_row "$MP_ID")" ]] || { error "'${app}' was not installed from the marketplace"; exit 1; }
}

_mp_password() {
    local app="${1:-}" kind page; shift || true
    parse_args "$@"
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/app.sh"
    _mp_app_id "$app"
    [[ "$(_mp_f "$MP_ID" login)" != "none" ]] || { error "$(_mp_f "$MP_ID" name) has no administrator, and no password to change"; exit 1; }
    _mp_password_read || exit 1
    MP_HOST=$(app_get "$app" domain); MP_PERSON="Administrator"
    MP_LOGIN=$(app_get "$app" marketplace_login); MP_EMAIL="$MP_LOGIN"
    kind=$(_mp_f "$MP_ID" login)
    case "$kind" in
        password|key) step "New $(_mp_who "$kind" | sed 's/^P/p/')..." ;;
        *) [[ -n "$MP_LOGIN" ]] || { error "'${app}' has no administrator on record"; exit 1; }
           step "New password for ${MP_LOGIN}..." ;;
    esac
    _mp_admin "$MP_ID" "$app" || { error "The password was not changed — the lines above say why"; exit 1; }
    success "$([[ "$kind" == "key" ]] && echo "API key" || echo "Password") changed"
    log_action "MARKETPLACE PASSWORD: ${MP_ID} app=${app} login=${MP_LOGIN:--}"
    echo ""
    page=$(_mp_f "$MP_ID" page); [[ "$page" != "/" && "$kind" != "key" ]] || page=""
    _mp_line "Address:" "$(_mp_url "$app")${page}"
    case "$kind" in password|key) ;; *) _mp_line "Username:" "$MP_LOGIN" ;; esac
    _mp_line "$([[ "$kind" == "key" ]] && echo "API key:" || echo "Password:")" "$MP_PASS" "shown only now"
    echo ""
}

_mp_update() {
    local app="${1:-}" tmp have="" name; shift || true
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/app.sh"
    _mp_app_id "$app"
    if [[ "$(_mp_f "$MP_ID" kind)" != "files" || "$MP_ID" == "wordpress" ]]; then
        info "$(_mp_f "$MP_ID" name): $(_mp_updates "$MP_ID" "$app")"
        return 0
    fi
    MP_EMAIL="" MP_LOGIN="" MP_PASS="" MP_PERSON="" MP_HOST=$(app_get "$app" domain)
    have=$(_mp_files_version "$MP_ID" "$app"); name=$(_mp_f "$MP_ID" name)
    tmp=$(mktemp -d); chmod 700 "$tmp"; MP_VERSION="" MP_BRANCH=""
    # These two find and fetch their next version themselves.
    [[ "$MP_ID" == "flarum" || "$MP_ID" == "freescout" ]] || _mp_fetch "$MP_ID" "$tmp" "$(app_get "$app" php)" || { rm -rf "$tmp"; exit 1; }
    if [[ -z "$MP_BRANCH" && -n "$MP_VERSION" && "$have" == "$MP_VERSION" ]]; then
        rm -rf "$tmp"; success "${name} ${have} is the current version"; return 0
    fi
    step "${name} ${have:-?} → ${MP_VERSION:-the current version}..."
    _mp_files_"$MP_ID" "$app" "$(app_get "$app" php)" update || {
        rm -rf "$tmp"
        if [[ "$(_mp_files_version "$MP_ID" "$app")" == "$have" ]]; then error "Not updated: ${app} is at ${have:-the version it had}"
        else error "${name} has the files of the new version, and a step after them failed: the lines above say why"; fi
        exit 1
    }
    rm -rf "$tmp"
    MP_VERSION=$(_mp_files_version "$MP_ID" "$app")
    reload_php_fpm "$(app_get "$app" php)" || true
    _mp_answers "$app" "$(_mp_f "$MP_ID" page)" || warn "It answers ${MP_CODE}: cipi app logs ${app} says why"
    if [[ "$MP_VERSION" == "$have" ]]; then success "${name} ${have} is the current version"; return 0; fi
    success "${name} ${MP_VERSION}"
    log_action "MARKETPLACE UPDATED: ${MP_ID} app=${app} ${have:-?} -> ${MP_VERSION}"
}

# ── The wizard of cipi app create ────────────────────────────

marketplace_wizard() {   # the flags already given are in ARG_*
    local id row name tagline
    local -a opts=()
    while IFS='|' read -r row name _ _ _ _ _ _ _ _ _ _ _ _ _ tagline; do
        opts+=("${row}|${name} — ${tagline}")
    done < <(_mp_catalog)
    read_choice "Application" "${opts[0]%%|*}" id "${opts[@]}"
    marketplace_install_run "$id"
}

marketplace_command() {
    local sub="${1:-list}"; shift || true
    case "$sub" in
        list|ls)        _mp_list "$@" ;;
        --*)            _mp_list "$sub" "$@" ;;
        show|info)      _mp_show "$@" ;;
        install|add)    _mp_install "$@" ;;
        password)       _mp_password "$@" ;;
        update|upgrade) _mp_update "$@" ;;
        *) error "Unknown: ${sub}"; echo "Use: list show install password update"; exit 1 ;;
    esac
}
