#!/bin/bash
#############################################
# Cipi — Application Management
#############################################

# The time of a notification is common.sh's (and follows `cipi notification
# timezone`); loaded on its own, this file still has a clock.
declare -f notify_now >/dev/null 2>&1 || notify_now() { date "$@" '+%Y-%m-%d %H:%M:%S %Z'; }

# Set by lib/marketplace.sh around app_create, and by nothing else: the entry
# being installed, and the name of one that runs on MySQL or MariaDB alone.
MP_ID="" MP_DB_ONLY=""

# ── COMING SOON ───────────────────────────────────────────

# The page a custom app with no repository answers with until its own files
# are there. One file, nothing fetched from anywhere: no web font, no image,
# no script or stylesheet of another site — the drawing is inline SVG, the
# type is the visitor's system font. In English. It follows the visitor's
# light or dark theme, and stays still for who asked for less motion. Not
# indexed.
#
# It carries no name but the site's own: it is what the visitors of whoever
# runs the server see.
_app_coming_soon_page() {   # <domain>
    local page
    page=$(cat <<'HTML'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex, nofollow">
<meta name="color-scheme" content="light dark">
<title>__DOMAIN__ — Coming soon</title>
<link rel="icon" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 32 32'%3E%3Crect x='3' y='5' width='26' height='22' rx='5' fill='%23fff' stroke='%231c1b1a' stroke-width='2.5'/%3E%3Ccircle cx='12' cy='15' r='2' fill='%231c1b1a'/%3E%3Ccircle cx='20' cy='15' r='2' fill='%231c1b1a'/%3E%3Cpath d='M12 20q4 3.5 8 0' fill='none' stroke='%231c1b1a' stroke-width='2' stroke-linecap='round'/%3E%3C/svg%3E">
<style>
  :root {
    --bg: #faf9f7; --ink: #1c1b1a; --soft: #6b6762; --line: #e3dfd9;
    --face: #ffffff; --accent: #5b5bd6;
  }
  @media (prefers-color-scheme: dark) {
    :root {
      --bg: #121214; --ink: #f1f0ed; --soft: #9c988f; --line: #2a2a30;
      --face: #1a1a1e; --accent: #9b9bf5;
    }
  }
  * { box-sizing: border-box; margin: 0; padding: 0; }
  html, body { height: 100%; }
  body {
    display: flex; align-items: center; justify-content: center;
    padding: 2rem 1.5rem;
    background: var(--bg); color: var(--ink);
    font: 400 1rem/1.5 ui-sans-serif, system-ui, -apple-system, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
    -webkit-font-smoothing: antialiased; text-rendering: optimizeLegibility;
  }
  main { width: 100%; max-width: 34rem; text-align: center; }
  .pal { display: block; width: 9.5rem; height: auto; margin: 0 auto 1.75rem; overflow: visible; }
  .pal * { transform-box: fill-box; transform-origin: center; }
  .bob { animation: bob 4.5s ease-in-out infinite; }
  .shade { fill: var(--ink); opacity: .14; animation: shade 4.5s ease-in-out infinite; }
  .frame { fill: var(--face); stroke: var(--ink); stroke-width: 3; }
  .bar { fill: none; stroke: var(--ink); stroke-width: 3; }
  .dot { fill: var(--line); }
  .dot.on { fill: var(--accent); }
  .eye { fill: var(--ink); animation: blink 5.5s infinite; }
  .smile { fill: none; stroke: var(--ink); stroke-width: 3; stroke-linecap: round; }
  .cheek { fill: var(--accent); opacity: .22; }
  .spark { fill: var(--accent); animation: twinkle 2.8s ease-in-out infinite; }
  .spark.b { animation-delay: 1.4s; }
  h1 { font-size: clamp(2.1rem, 7vw, 3.25rem); line-height: 1.08; font-weight: 700; letter-spacing: -.035em; }
  .lead { margin-top: .9rem; font-size: 1.0625rem; color: var(--soft); }
  .lead strong { color: var(--ink); font-weight: 600; overflow-wrap: anywhere; }
  .note { margin-top: 1.6rem; padding-top: 1.1rem; border-top: 1px solid var(--line); font-size: .875rem; color: var(--soft); }
  @keyframes bob { 0%, 100% { transform: translateY(0); } 50% { transform: translateY(-7px); } }
  @keyframes shade { 0%, 100% { transform: scaleX(1); opacity: .14; } 50% { transform: scaleX(.84); opacity: .08; } }
  @keyframes blink { 0%, 93%, 100% { transform: scaleY(1); } 96% { transform: scaleY(.08); } }
  @keyframes twinkle { 0%, 100% { opacity: .2; transform: scale(.7) rotate(0deg); } 50% { opacity: 1; transform: scale(1.05) rotate(20deg); } }
  @media (prefers-reduced-motion: reduce) { .bob, .shade, .eye, .spark { animation: none; } }
</style>
</head>
<body>
<main>
  <svg class="pal" viewBox="0 0 160 150" role="img" aria-hidden="true" focusable="false">
    <ellipse class="shade" cx="80" cy="139" rx="38" ry="5"/>
    <g class="bob">
      <path class="spark" d="M139 8l2.4 6.6L148 17l-6.6 2.4L139 26l-2.4-6.6L130 17l6.6-2.4z"/>
      <path class="spark b" d="M17 36l1.6 4.4L23 42l-4.4 1.6L17 48l-1.6-4.4L11 42l4.4-1.6z"/>
      <rect class="frame" x="24" y="22" width="112" height="92" rx="16"/>
      <path class="bar" d="M24 46h112"/>
      <circle class="dot on" cx="40" cy="34" r="3.5"/>
      <circle class="dot" cx="52" cy="34" r="3.5"/>
      <circle class="dot" cx="64" cy="34" r="3.5"/>
      <circle class="cheek" cx="52" cy="88" r="6.5"/>
      <circle class="cheek" cx="108" cy="88" r="6.5"/>
      <ellipse class="eye" cx="64" cy="74" rx="4.5" ry="5.5"/>
      <ellipse class="eye" cx="96" cy="74" rx="4.5" ry="5.5"/>
      <path class="smile" d="M68 90q12 11 24 0"/>
    </g>
  </svg>
  <h1 id="title">Coming soon</h1>
  <p class="lead"><strong id="host">__DOMAIN__</strong> <span id="lead">is getting ready.</span></p>
  <p class="note" id="note">Good things take a little setup. Check back in a while.</p>
</main>
<script>
(function () {
  // The name it was asked for: an alias shows its own, a wildcard its host.
  var host = location.hostname;
  if (host) {
    document.getElementById('host').textContent = host;
    document.title = host + ' \u2014 Coming soon';
  }
})();
</script>
</body>
</html>
HTML
)
    printf '%s\n' "${page//__DOMAIN__/${1:-}}"
}

# The name the page is saved under, in the document root. It is the last
# entry of the vhost's `index`: nginx serves it only while the folder has
# neither an index.html nor an index.php, so the site that is uploaded takes
# its place by being there — WordPress's index.php included, which an
# index.html placeholder would have kept hidden until someone deleted it.
[[ -z "${APP_COMING_SOON_FILE:-}" ]] && readonly APP_COMING_SOON_FILE="coming-soon.html"

# Puts the page where nginx serves the app from: htdocs, or the folder in it
# that is the document root.
_app_coming_soon_install() {   # <home> <docroot> <domain>
    local webroot="${1}/htdocs${2:+/${2}}"
    mkdir -p "$webroot" || return 1
    _app_coming_soon_page "$3" > "${webroot}/${APP_COMING_SOON_FILE}" || return 1
    chmod 644 "${webroot}/${APP_COMING_SOON_FILE}"
}

# A custom app's document root, inside ~/htdocs: empty for htdocs itself, or
# a folder in it ("www", "public", "web/public"). Printed without the slashes
# around it; 1 when it is not a folder name — it becomes a directory and an
# nginx root, so "..", a hidden folder or anything but letters, digits, dots,
# dashes and underscores is refused.
_app_docroot_clean() {   # <docroot as given>
    local d="${1:-}"
    while [[ "$d" == *//* ]]; do d="${d//\/\//\/}"; done
    d="${d#/}"; d="${d%/}"
    [[ "$d" == "." ]] && d=""
    if [[ -n "$d" && ! "$d" =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]*(/[A-Za-z0-9_-][A-Za-z0-9._-]*)*$ ]]; then
        return 1
    fi
    printf '%s' "$d"
}

# ── a database made with a custom or a Node app (cipi app create --db=NAME) ──
#
# Checked before anything of the app is created: the kind of app, the name,
# the engine (--engine=, a menu at a terminal with two engines installed, the
# server's default) and that no database of that name is there — --db makes
# one, it does not take one over. Sets APP_CREATE_DB_ENGINE; 1 with the reason.
_app_create_db_check() {   # <laravel|custom|node|wordpress|symfony> <app> <database>
    local app_type="$1" app="$2" name="$3" engine="${ARG_engine:-}"
    APP_CREATE_DB_ENGINE=""
    if [[ "$app_type" == "laravel" ]]; then
        error "--db is for custom and Node apps: a Laravel app is created with its own database, named '${app}' and written to its .env."
        echo "  One more database for it, afterwards: cipi db create --name=${name} --app=${app}"
        return 1
    fi
    validate_db_name "$name" || {
        error "Invalid database name '${name}': lowercase letters, digits and _, starting with a letter (2-64 characters)"
        return 1
    }
    db_ensure_engine_state
    if ! db_engine_is_installed mariadb && ! db_engine_is_installed pgsql; then
        error "No database server on this machine: '${name}' cannot be made here."
        echo "  One elsewhere: --db-host= --db-name= --db-user= --db-password=   ·   none for now: --no-db   ·   a server here: cipi db install <engine>"
        return 1
    fi
    # WordPress speaks MySQL only: no menu, and PostgreSQL is refused.
    if [[ "$app_type" == "wordpress" ]]; then
        if [[ -n "$engine" && "$engine" != "true" ]]; then
            engine=$(db_normalize_engine "$engine") || { error "Invalid engine. Use: mariadb"; return 1; }
            [[ "$engine" == "mariadb" ]] || { error "WordPress runs on $(db_mysql_label) only — --engine=mariadb, or leave it out"; return 1; }
        fi
        engine="mariadb"
    fi
    if [[ -z "$engine" || "$engine" == "true" ]]; then
        engine=""
        # No --engine: the server's default — and PostgreSQL for a Laravel Rust
        # app where it is installed: the driver is compiled into the binary,
        # and Laravel's skeleton builds PostgreSQL's alone (rust_default_engine).
        # A Laravel Go app the same: its skeleton lists PostgreSQL's driver
        # alone (go_default_engine).
        local preferred; preferred=$(db_get_default_engine)
        if [[ "${is_rust:-false}" == true ]] && declare -f rust_default_engine >/dev/null 2>&1; then
            preferred=$(rust_default_engine)
        fi
        if [[ "${is_go:-false}" == true ]] && declare -f go_default_engine >/dev/null 2>&1; then
            preferred=$(go_default_engine)
        fi
        if [[ -t 0 ]] && db_engine_is_installed mariadb && db_engine_is_installed pgsql; then
            read_choice "Database engine" "$preferred" engine "mariadb|$(db_mysql_label)" "pgsql|PostgreSQL"
        fi
        [[ -n "$engine" ]] || engine="$preferred"
    fi
    engine=$(db_normalize_engine "$engine") || { error "Invalid engine. Use: mariadb pgsql"; return 1; }
    db_require_engine "$engine" >/dev/null || return 1
    if vault_read databases.json 2>/dev/null | jq -e --arg e "$engine" --arg n "$name" '.[$e][$n]' &>/dev/null \
        || db_database_exists "$engine" "$name"; then
        error "Database '${name}' already exists on $(_db_engine_shown "$engine")"
        echo "  --db makes a new one. To show this one as the app's, once the app is there: cipi db link ${name} ${app}"
        return 1
    fi
    APP_CREATE_DB_ENGINE="$engine"
}

# The database itself: its user has its name, the password is made here and
# left in APP_CREATE_DB_PASS for the summary — shown once, like the app's own.
_app_create_db_make() {   # <database> <engine>
    local name="$1" engine="$2"
    APP_CREATE_DB_PASS=$(generate_password 40)
    step "Database ${name} ($(db_engine_label "$engine"))..."
    db_create_database "$engine" "$name" "$name" "$APP_CREATE_DB_PASS" || return 1
    _db_meta_set "$engine" "$name" "$name"
    success "Database ${name} ($(db_engine_label "$engine"))"
}

# The branch of a new app when no --branch was given. Asks the repository
# (git_remote_branches): APP_BRANCH is the one assumed — main — when the
# repository has it, else the branch it calls its default, else its only one;
# APP_BRANCH_ASSUMED is true when the repository could not be read, and the
# first deploy asks again (_deploy_branch_resolve).
_app_create_branch_pick() {   # <app> <repository> <assumed branch>
    local picked=""
    APP_BRANCH="$3"; APP_BRANCH_ASSUMED=false
    if git_remote_branches "$1" "$2"; then
        picked=$(git_branch_pick "$3") || picked=""
        if [[ -n "$picked" && "$picked" != "$3" ]]; then
            info "The repository has no '${3}' branch: this app deploys its default, '${picked}'"
            APP_BRANCH="$picked"
        fi
    else
        APP_BRANCH_ASSUMED=true
    fi
    return 0
}

# ── CREATE ────────────────────────────────────────────────────

app_create() {
    parse_args "$@"
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/db.sh"
    local app_user="${ARG_user:-}" domain="${ARG_domain:-}" repository="${ARG_repository:-}"
    # No --php: the server's PHP (8.6 on a server installed with Cipi 5.9.1
    # or later, 8.5 on the ones before) — see php_app_default.
    local branch="${ARG_branch:-main}" php_ver="${ARG_php:-}"
    # No --branch: main when the repository has one, else the branch the
    # repository calls its default (section 3c, once the key is there).
    local branch_given=true branch_assumed=false
    [[ -z "${ARG_branch:-}" || "${ARG_branch:-}" == "true" ]] && { branch_given=false; branch="main"; }
    [[ -n "$php_ver" ]] || php_ver=$(php_app_default)
    local env_label="${ARG_env:-production}"
    local is_custom="${ARG_custom:-false}"
    local db_engine="${ARG_engine:-}"
    local octane_server="" octane_port="" valkey_port=""

    # WordPress and Symfony, deployed in releases (lib/frameworks.sh):
    # --wordpress, --symfony, or --framework=wordpress|symfony — the Node
    # frameworks (--framework=next, vite…) stay Node's.
    local php_fw=""
    case "${ARG_framework:-}" in
        wordpress|symfony) php_fw="$ARG_framework"; unset ARG_framework ;;
    esac
    if [[ "${ARG_wordpress:-}" == "true" ]]; then
        [[ "$php_fw" == "symfony" ]] && { error "--wordpress and --symfony exclude each other"; exit 1; }
        php_fw="wordpress"
    fi
    if [[ "${ARG_symfony:-}" == "true" ]]; then
        [[ "$php_fw" == "wordpress" ]] && { error "--wordpress and --symfony exclude each other"; exit 1; }
        php_fw="symfony"
    fi

    # Symfony: Messenger workers made with the app — --worker (the async
    # transport of Symfony's recipe) or --worker=high,async — and the
    # Scheduler's, which is a transport too: --scheduler (scheduler_default)
    # or --scheduler=reports. Later: cipi worker add|remove.
    local sf_workers=() sf_x sf_list
    if [[ "$php_fw" == "symfony" ]]; then
        if [[ -n "${ARG_worker+x}" && "${ARG_worker}" != "false" ]]; then
            sf_list="${ARG_worker}"; [[ "$sf_list" == "true" || -z "$sf_list" ]] && sf_list="async"
            for sf_x in ${sf_list//,/ }; do
                [[ "$sf_x" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,62}$ ]] || { error "Invalid --worker '${sf_x}': a Messenger transport name, e.g. async"; exit 1; }
                sf_workers+=("$sf_x")
            done
        fi
        if [[ -n "${ARG_scheduler+x}" && "${ARG_scheduler}" != "false" ]]; then
            sf_list="${ARG_scheduler}"; [[ "$sf_list" == "true" || -z "$sf_list" ]] && sf_list="default"
            for sf_x in ${sf_list//,/ }; do
                [[ "$sf_x" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,50}$ ]] || { error "Invalid --scheduler '${sf_x}': the name of a schedule, e.g. default"; exit 1; }
                sf_workers+=("scheduler_${sf_x}")
            done
        fi
    elif [[ -n "${ARG_worker+x}" ]]; then
        error "--worker is for Symfony apps (--symfony): a Laravel app has its default worker, and more with cipi worker add"; exit 1
    fi

    # Laravel Rust (lib/rust.sh): --rust, or --framework=laravel-rust — a
    # server compiled from the repository, on the blue/green slots of the
    # Node family.
    local is_rust=false
    [[ "${ARG_rust:-}" == "true" || "${ARG_framework:-}" == "laravel-rust" ]] && is_rust=true
    if [[ "$is_rust" == true ]]; then
        [[ -z "$php_fw" && "$is_custom" != "true" && -z "${ARG_octane+x}" ]] \
            || { error "--rust cannot be combined with --custom, --octane, --wordpress or --symfony"; exit 1; }
        case "${ARG_framework:-laravel-rust}" in
            laravel-rust) ;;
            *) error "--rust cannot be combined with --framework=${ARG_framework}"; exit 1 ;;
        esac
        case "${ARG_node:-ssr}" in
            ssr|true) ;;
            *) error "--rust cannot be combined with --node=${ARG_node}: a Laravel Rust app is a server"; exit 1 ;;
        esac
        ARG_node="ssr"; ARG_framework="laravel-rust"
    fi

    # Laravel Go (lib/go.sh): --go, or --framework=laravel-go — the same kind
    # of server, compiled from the repository, on the same slots.
    local is_go=false
    [[ "${ARG_go:-}" == "true" || "${ARG_framework:-}" == "laravel-go" ]] && is_go=true
    if [[ "$is_go" == true ]]; then
        [[ "$is_rust" != true ]] || { error "--go cannot be combined with --rust"; exit 1; }
        [[ -z "$php_fw" && "$is_custom" != "true" && -z "${ARG_octane+x}" ]] \
            || { error "--go cannot be combined with --custom, --octane, --wordpress or --symfony"; exit 1; }
        case "${ARG_framework:-laravel-go}" in
            laravel-go) ;;
            *) error "--go cannot be combined with --framework=${ARG_framework}"; exit 1 ;;
        esac
        case "${ARG_node:-ssr}" in
            ssr|true) ;;
            *) error "--go cannot be combined with --node=${ARG_node}: a Laravel Go app is a server"; exit 1 ;;
        esac
        ARG_node="ssr"; ARG_framework="laravel-go"
    fi

    # Wizard, first step: what kind of app. Asked on a terminal when no flag
    # already says it (--custom, --octane, --node, --framework, --wordpress,
    # --symfony, --rust, --go); the panel API passes flags and never sees a menu.
    if [[ -t 0 && "$is_custom" != "true" && -z "${ARG_octane+x}" && -z "${ARG_node+x}" && -z "${ARG_framework:-}" && -z "$php_fw" ]]; then
        local kind
        read_choice "App type" "laravel" kind \
            "laravel|Laravel — PHP-FPM or Octane, database, queue worker, scheduler" \
            "rust|Laravel Rust (beta) — compiled on deploy, blue/green, database, queue worker, scheduler" \
            "go|Laravel Go (beta) — compiled on deploy, blue/green, database, queue worker, scheduler" \
            "wordpress|WordPress — from Git, zero-downtime releases, uploads kept across deploys" \
            "symfony|Symfony — from Git, zero-downtime releases, Doctrine migrations" \
            "custom|Plain PHP or static site — Git optional (SFTP only without it)" \
            "spa|Node, client-side app — Vite + React/Vue/Svelte, built and served by nginx" \
            "static|Node, pre-rendered site — Astro, Nuxt generate, Next export" \
            "ssr|Node, server-rendered — Next, Nuxt, SvelteKit, Astro, Remix; blue/green deploys" \
            "marketplace|Marketplace — ready-made, installed and configured: WordPress, Matomo, Moodle, Kimai, Hackly… (26)"
        if [[ "$kind" == "marketplace" ]]; then
            # shellcheck source=/dev/null
            source "${CIPI_LIB}/marketplace.sh"
            marketplace_wizard
            return 0
        fi
        case "$kind" in
            custom)            is_custom="true" ;;
            wordpress|symfony) php_fw="$kind" ;;
            spa|static|ssr)    ARG_node="$kind" ;;
            rust)              is_rust=true; ARG_node="ssr"; ARG_framework="laravel-rust" ;;
            go)                is_go=true; ARG_node="ssr"; ARG_framework="laravel-go" ;;
        esac
        if [[ "$kind" == "laravel" ]]; then
            local runtime
            read_choice "Runtime" "fpm" runtime \
                "fpm|PHP-FPM — a pool per app behind nginx" \
                "octane|Laravel Octane (FrankenPHP) — long-running workers; needs laravel/octane in the project"
            [[ "$runtime" == "octane" ]] && ARG_octane="frankenphp"
        elif [[ "$kind" == "spa" ]]; then
            local fw
            read_choice "Framework" "vite" fw \
                "vite|Vite — React, Vue, Svelte (npm run build → dist)" \
                "none|Other — npm run build → dist"
            [[ "$fw" != "none" ]] && ARG_framework="$fw"
        elif [[ "$kind" == "ssr" && "$is_rust" != true ]]; then
            local fw
            read_choice "Framework" "next" fw \
                "next|Next.js" "nuxt|Nuxt" "sveltekit|SvelteKit" "astro|Astro (server output)" "remix|Remix" \
                "none|Other — npm run build, then a start command of your own"
            if [[ "$fw" == "none" ]]; then
                read_input "Start command (a runner and plain arguments)" "npm run start" ARG_start
            else
                ARG_framework="$fw"
            fi
        elif [[ "$kind" == "static" ]]; then
            read_input "Build command" "npm run build" ARG_build
            read_input "Output directory" "dist" ARG_output
        fi
    fi

    # App type: laravel (default), custom, wordpress, symfony, or node
    local app_type="laravel"
    [[ "$is_custom" == "true" ]] && app_type="custom"
    if [[ -n "$php_fw" ]]; then
        [[ "$is_custom" == "true" || -n "${ARG_octane+x}" || -n "${ARG_node+x}" || -n "${ARG_framework:-}" ]] && {
            error "--${php_fw} cannot be combined with --custom, --octane, --node or a Node --framework"; exit 1; }
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/frameworks.sh"
        app_type="$php_fw"
    fi

    # Valkey: an instance of its own (default) or the server's shared one.
    case "${ARG_valkey:-own}" in
        own|shared) ;;
        *) error "Invalid --valkey value. Use: own (default) or shared"; exit 1 ;;
    esac

    # Optional Laravel Octane (FrankenPHP) — parallel to PHP-FPM apps
    if [[ -n "${ARG_octane+x}" ]]; then
        octane_server=$(_normalize_octane_arg "${ARG_octane}") || {
            error "Invalid --octane value. Use: frankenphp (or --octane with no value)"
            exit 1
        }
    fi
    if [[ -n "$octane_server" && "$app_type" == "custom" ]]; then
        error "Octane is only available for Laravel apps (not --custom)"
        exit 1
    fi

    # Node frontend app: --node=spa|static|ssr and/or --framework=… (lib/node.sh)
    if [[ -n "${ARG_node+x}" || -n "${ARG_framework:-}" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/node.sh"
        [[ "$app_type" == "custom" || -n "$octane_server" ]] && {
            error "--node cannot be combined with --custom or --octane"; exit 1; }
        _node_resolve_create_opts || exit 1
        app_type="node"
    fi
    # --php-entry: the PHP files the app runs (cipi php entry) — a list, or
    # off. Laravel and custom apps have one to set; the others do not.
    local php_entry_new=""
    if [[ -n "${ARG_php_entry:-}" && "${ARG_php_entry}" != "true" && "${ARG_php_entry}" != "off" ]]; then
        if [[ ( "$app_type" != "laravel" && "$app_type" != "custom" ) || -n "$octane_server" ]]; then
            error "--php-entry is for Laravel (PHP-FPM) and custom apps: the other types have no list of PHP files to set"; exit 1
        fi
        php_entry_new=$(php_entry_normalize "${ARG_php_entry}") || {
            error "--php-entry: .php files under the document root, comma-separated — index.php,admin/tool.php — or off"; exit 1; }
    fi
    # Laravel Rust: a queue worker and the scheduler unless told otherwise,
    # as a Laravel app has them.
    local rust_queue=false rust_scheduler=false rust_ssr=false
    if [[ "$is_rust" == true ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/rust.sh"
        rust_queue=true; rust_scheduler=true
        [[ "${ARG_no_queue:-}" == "true" ]] && rust_queue=false
        [[ "${ARG_no_scheduler:-}" == "true" ]] && rust_scheduler=false
        # --ssr: Inertia's server-side rendering, a Node process beside the app.
        if [[ -n "${ARG_ssr+x}" ]]; then
            rust_ssr=$(rust_bool "${ARG_ssr}") || { error "--ssr, --ssr=on or --ssr=off"; exit 1; }
        fi
        if [[ "$rust_ssr" == true ]]; then
            local ssr_holder; ssr_holder=$(rust_ssr_holder)
            [[ -z "$ssr_holder" ]] || { error "$(rust_ssr_taken_msg "$ssr_holder")"; exit 1; }
            # The frontend build that also writes bootstrap/ssr/, unless --build names another.
            [[ -n "${ARG_build:-}" ]] || NODE_OPT_BUILD="$RUST_SSR_BUILD"
        fi
    fi
    # Laravel Go: the same three, on by default and turned off the same way.
    local go_queue=false go_scheduler=false go_ssr=false go_ssr_port="" go_main=""
    if [[ "$is_go" == true ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/go.sh"
        go_queue=true; go_scheduler=true
        [[ "${ARG_no_queue:-}" == "true" ]] && go_queue=false
        [[ "${ARG_no_scheduler:-}" == "true" ]] && go_scheduler=false
        if [[ -n "${ARG_ssr+x}" ]]; then
            go_ssr=$(go_bool "${ARG_ssr}") || { error "--ssr, --ssr=on or --ssr=off"; exit 1; }
        fi
        if [[ "$go_ssr" == true ]]; then
            # Each Laravel Go app's SSR server has a port of its own (lib/go.sh).
            go_ssr_port=$(go_ssr_allocate_port) || { error "No free port for Inertia SSR in ${GO_SSR_PORT_MIN}–${GO_SSR_PORT_MAX}"; exit 1; }
            [[ -n "${ARG_build:-}" ]] || NODE_OPT_BUILD="$GO_SSR_BUILD"
        fi
        # --go-main: the main package, when it is not the repository's root.
        if [[ -n "${ARG_go_main:-}" && "${ARG_go_main}" != "true" ]]; then
            go_main_valid "${ARG_go_main}" || { error "--go-main is a directory of the repository, as go build takes it: ./cmd/server"; exit 1; }
            [[ "${ARG_go_main}" == "." ]] || go_main="${ARG_go_main}"
        fi
    fi
    if [[ "$is_go" != true && -n "${ARG_go_main+x}" ]]; then
        error "--go-main is for Laravel Go apps (--go)"; exit 1
    fi
    if [[ "$is_rust" != true && "$is_go" != true ]] \
       && [[ "${ARG_no_queue:-}" == "true" || "${ARG_no_scheduler:-}" == "true" || -n "${ARG_ssr+x}" ]]; then
        error "--no-queue, --no-scheduler and --ssr are for Laravel Rust and Laravel Go apps (--rust, --go)"; exit 1
    fi

    # A database that is not one of this server's (lib/app-db.sh): SQLite
    # (--sqlite), or one elsewhere (--db-host=…). And a server that has no
    # database server at all: there the app needs one of the two, below.
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/app-db.sh"
    local db_kind="" db_server=true
    case "$app_type" in
        laravel|wordpress|symfony) db_kind="$app_type" ;;
        node) if [[ "$is_rust" == true ]]; then db_kind="rust"; elif [[ "$is_go" == true ]]; then db_kind="go"; fi ;;
        # A marketplace entry whose settings Cipi writes itself.
        custom) [[ -z "$MP_DB_ONLY" ]] || db_kind="files" ;;
    esac
    app_db_flags "$db_kind" || exit 1
    db_ensure_engine_state
    if ! db_engine_is_installed mariadb && ! db_engine_is_installed pgsql; then db_server=false; fi

    # Database engine (Laravel only) — chosen right after the type, before the
    # details. One engine installed: nothing to choose.
    if [[ "$app_type" == "laravel" ]]; then
        local default_engine
        default_engine=$(db_get_default_engine)
        if [[ "$db_server" == false || -n "$APPDB_AT" ]]; then
            # No database of its own on this server: the engine (--engine=,
            # else the server's default) is only the one its entry names.
            [[ -z "$db_engine" ]] && db_engine="${APPDB_ENGINE:-$default_engine}"
            db_engine=$(db_normalize_engine "$db_engine") || { error "Invalid engine. Use: mariadb pgsql"; exit 1; }
        else
        if [[ -z "$db_engine" ]]; then
            local -a _eng_choices=()
            db_engine_is_installed mariadb && _eng_choices+=("mariadb|$(db_mysql_label)")
            db_engine_is_installed pgsql   && _eng_choices+=("pgsql|PostgreSQL")
            [[ ${#_eng_choices[@]} -gt 1 ]] && read_choice "Database engine" "$default_engine" db_engine "${_eng_choices[@]}"
        fi
        [[ -z "$db_engine" ]] && db_engine="$default_engine"
        db_engine=$(db_normalize_engine "$db_engine") || { error "Invalid engine. Use: mariadb pgsql"; exit 1; }
        db_require_engine "$db_engine" >/dev/null || exit 1
        fi
    else
        db_engine=""
    fi

    # Interactive prompts for missing fields
    [[ -z "$app_user" ]]    && read_input "App username (lowercase, min 3 chars)" "" app_user
    [[ -z "$domain" ]]      && read_input "Primary domain" "" domain
    if [[ "$app_type" == "custom" ]]; then
        # Asked on a terminal only. The panel sends no --repository for an
        # SFTP-only app: the prompt then read end-of-file, and the command
        # ended right there with the question as its only output.
        if [[ -z "$repository" && "${ARG_repository+x}" != x && -t 0 ]]; then
            read_input "Git — leave empty to use SFTP only (no repository)" "" repository
        fi
    else
        [[ -z "$repository" ]] && read_input "Git repository URL (SSH)" "" repository
    fi
    [[ "$app_type" == "laravel" && -z "$repository" ]] && { error "Git repository is required for Laravel apps"; exit 1; }
    if [[ -n "$php_fw" && -z "$repository" ]]; then
        error "Git repository is required for $(fw_label "$php_fw") apps: each deploy is a release of it"
        echo "  A site uploaded over SFTP, with no repository, is a custom app: cipi app create --custom"
        exit 1
    fi
    [[ "$is_rust" == true && -z "$repository" ]] && { error "Git repository is required for Laravel Rust apps: each deploy builds a release of it"; exit 1; }
    [[ "$is_go" == true && -z "$repository" ]] && { error "Git repository is required for Laravel Go apps: each deploy builds a release of it"; exit 1; }
    [[ "$app_type" == "node" && -z "$repository" ]] && { error "Git repository is required for Node apps"; exit 1; }
    if [[ "$app_type" == "custom" && -z "$repository" ]]; then
        branch=""
    elif [[ "$branch_given" == false ]]; then
        # Enter leaves it to the repository. Read as the other answers are — a
        # terminal, or the lines a script feeds — and no answer is not an error.
        local branch_typed=""
        echo -e -n "${CYAN}Branch${NC} [main, or the repository's default]: "
        read -r branch_typed || echo ""
        if [[ -n "$branch_typed" ]]; then branch="$branch_typed"; branch_given=true; fi
    fi
    # The environment label picks cipi-<env>.yml over cipi.yml and is written
    # to .env (APP_ENV, CIPI_ENV). Asked only on a terminal: it has a default.
    if [[ -z "${ARG_env:-}" && -t 0 ]]; then
        read_input "Environment (production, staging, …)" "$env_label" env_label
    fi
    # A Node app is not asked: PHP only runs Deployer and the webhook
    # receiver there, and the server's own (php_app_default, above) does.
    if [[ "$app_type" != "node" && -z "${ARG_php:-}" ]]; then
        read_input "PHP version" "$php_ver" php_ver
    fi

    # Asset build (Laravel): runs inside every deploy after composer install
    # and before the release goes live — the same setting as
    # cipi app edit --node-build. Node apps declare theirs as --build; custom
    # apps have no build step.
    local node_build="${ARG_node_build:-}"
    if [[ "$app_type" == "laravel" || -n "$php_fw" ]]; then
        if [[ -z "${ARG_node_build+x}" && -t 0 ]]; then
            echo -e "  Asset build on every deploy, e.g. ${CYAN}npm ci && npm run build${NC} — empty for none"
            read_input "Build command" "" node_build
        fi
        _validate_node_build_cmd "$node_build" || {
            error "Invalid build command. Use npm/npx/yarn/pnpm/bun/node and safe characters only."; exit 1; }
    elif [[ -n "$node_build" ]]; then
        error "--node-build is for Laravel apps, and WordPress and Symfony ones (Node apps take --build=; custom apps have no build step)"; exit 1
    fi

    # Custom app: docroot only (Nginx always uses index.php)
    local docroot=""
    if [[ "$app_type" == "custom" ]]; then
        docroot="${ARG_docroot:-}"
        # Asked on a terminal only: the panel sends no --docroot for htdocs
        # itself, and the prompt then read end-of-file and stopped the create.
        if [[ -z "$docroot" && -t 0 ]]; then
            echo -e "  Document root, inside ${CYAN}~/htdocs${NC} — ${CYAN}/${NC} is htdocs itself (default); or a folder in it: ${CYAN}www${NC}, ${CYAN}dist${NC}, ${CYAN}public${NC}"
            read_input "Docroot" "/" docroot
        fi
        # It becomes a directory and nginx's root: a folder name, nothing else.
        docroot=$(_app_docroot_clean "$docroot") || {
            error "Invalid docroot. A folder inside htdocs: www, public, dist, web/public — or / for htdocs itself"; exit 1
        }
    fi

    # WordPress: the root of the repository, web/ (Bedrock) or public/
    # (Radicle). Symfony: public/.
    if [[ -n "$php_fw" ]]; then
        if [[ "$php_fw" == "wordpress" && -z "${ARG_docroot+x}" && -t 0 ]]; then
            local wp_layout
            read_choice "WordPress layout" "classic" wp_layout \
                "classic|WordPress at the root of the repository (wp-config.php written by Cipi)" \
                "bedrock|Bedrock (roots.io) — served from web/, configured by .env" \
                "radicle|Radicle (roots.io) — served from public/, WordPress in public/wp, configured by .env"
            [[ "$wp_layout" == "bedrock" ]] && ARG_docroot="web"
            [[ "$wp_layout" == "radicle" ]] && ARG_docroot="public"
        fi
        if [[ -n "${ARG_docroot+x}" && "${ARG_docroot}" != "true" ]]; then
            docroot=$(_app_docroot_clean "${ARG_docroot}") || {
                error "Invalid docroot. A folder inside the repository: public, web — or / for its root"; exit 1; }
        else
            docroot=$(fw_default_docroot "$php_fw")
        fi
        if [[ "$php_fw" == "wordpress" && -n "$docroot" ]] && ! fw_wp_reads_dotenv "$docroot"; then
            error "A WordPress app is served from the root of its repository, from web/ (Bedrock): --docroot=web, or from public/ (Radicle): --docroot=public"
            exit 1
        fi
    fi

    # --shared-dirs: directories the app writes to while it runs, kept in
    # ~/shared beside the ones its type shares (lib/common.sh). A Node app's
    # are its own (node_shared_dirs, read above); a custom app has no releases.
    local shared_new=""
    if [[ -n "${ARG_shared_dirs+x}" && ( "$app_type" != "node" || "$is_rust" == true || "$is_go" == true ) ]]; then
        [[ "${ARG_shared_dirs}" != "true" ]] || { error "--shared-dirs needs a value: --shared-dirs=public/uploads"; exit 1; }
        local shared_kind="laravel"
        [[ -n "$php_fw" ]] && shared_kind="$php_fw"
        [[ "$is_rust" == true ]] && shared_kind="rust"
        [[ "$is_go" == true ]] && shared_kind="go"
        [[ "$app_type" == "custom" ]] && shared_kind="custom"
        shared_new=$(shared_dirs_clean "$shared_kind" "${ARG_shared_dirs}" "$docroot") || exit 1
    fi
    # --switch=recreate: an app with a server of its own that cannot run twice.
    local switch_new=""
    if [[ -n "${ARG_switch+x}" ]]; then
        switch_new=$(_app_switch_normalize "${ARG_switch}") || {
            error "--switch must be bluegreen or recreate"; exit 1; }
        [[ "$app_type" == "node" && "${NODE_OPT_MODE:-}" == "ssr" ]] || {
            error "--switch is for apps that run a server of their own: --node=ssr, --rust, --go"; exit 1; }
    fi

    # A new database for a custom or a Node app: --db=NAME (--db alone: the
    # app's name), or asked at a terminal — the WordPress of a custom app needs
    # one, and until now it took a second command (cipi db create --name=NAME
    # --app=<app>). Made with the app and linked to it. A Laravel app has its
    # own, with the app's name, in its .env: it takes no other here.
    local db_new="" db_new_engine="" db_new_pass=""
    # No database server here, and none asked for by name (--db=): one
    # elsewhere or SQLite, asked at a terminal (lib/app-db.sh).
    if [[ "$db_server" == false && -n "$db_kind" && -z "$APPDB_AT" && -z "${ARG_db+x}" ]] \
       && [[ "$db_kind" == "laravel" || "${ARG_no_db:-}" != "true" ]]; then
        app_db_ask || exit 1
    fi
    if [[ "${ARG_no_db:-}" != "true" && -z "$APPDB_AT" ]]; then
        if [[ -n "${ARG_db+x}" ]]; then
            db_new="${ARG_db}"
            [[ "$db_new" == "true" ]] && db_new="$app_user"
        elif [[ "$app_type" == "wordpress" || "$app_type" == "symfony" || "$is_rust" == true || "$is_go" == true ]]; then
            # WordPress cannot run without one, a Laravel Rust app — and a
            # Laravel Go one — keeps its sessions, cache and queue in one, and
            # a Symfony app gets what a Laravel app gets: named after the app,
            # unless --db= or --no-db.
            db_new="$app_user"
        elif [[ "$app_type" != "laravel" && "$db_server" == true && -t 0 ]]; then
            read_input "New database for this app — its name, or empty for none" "" db_new
        fi
    fi

    # Validate
    validate_username "$app_user"  || { error "Invalid username '${app_user}'"; exit 1; }
    validate_domain_or_wildcard "$domain" || { error "Invalid domain '${domain}'"; exit 1; }
    validate_php_version "$php_ver" || { error "Invalid PHP version. Use: 8.3 8.4 8.5 8.6"; exit 1; }
    [[ -n "$repository" ]] && { validate_git_repository "$repository" || { error "Invalid repository URL '${repository}'"; exit 1; }; }
    [[ -n "$branch" ]]     && { validate_git_branch "$branch"         || { error "Invalid branch name '${branch}'"; exit 1; }; }
    # --public: a public repository that is not yours (lib/git.sh) — read
    # over https, no deploy key and no webhook on it, deploys by hand.
    # Checked before anything is created: it has to be readable by anybody.
    local git_public=false
    if [[ "${ARG_public:-}" == "true" ]]; then
        [[ -n "$repository" ]] || { error "--public is for an app with a repository: --repository=https://…"; exit 1; }
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/git.sh"
        if ! git_public_readable "$repository"; then
            error "'${repository}' cannot be read without a key: it is not a public repository, or it cannot be reached from here"
            echo "  A private repository, or one of yours: leave --public out — Cipi adds a deploy key and a webhook to it."
            exit 1
        fi
        repository="$GIT_PUBLIC_URL"; git_public=true
    fi
    [[ "${ARG_env:-}" == "true" ]] && { error "--env needs a value: --env=staging"; exit 1; }
    validate_env_label "$env_label" || { error "Invalid --env '${env_label}'. ${ENV_LABEL_HELP}"; exit 1; }
    php_is_installed "$php_ver"    || { error "PHP $php_ver not installed. Run: cipi php install $php_ver"; exit 1; }
    # A PHP installed before its extensions were packaged (php_ext_pending).
    # A Node app is let through: PHP only runs Deployer and the webhook
    # receiver there, and neither uses redis, memcached or imagick.
    if [[ "$app_type" != "node" ]]; then
        php_ext_pending_refuse "$php_ver" "To use ${php_ver} anyway repeat the command with --force; cipi app create also takes another version: --php=" || exit 1
    fi
    app_exists "$app_user"         && { error "App '${app_user}' already exists"; exit 1; }
    id "$app_user" &>/dev/null     && { error "User '${app_user}' already exists"; exit 1; }
    domain_is_used_by_other_app "$domain" && { error "Domain '${domain}' is already used by app '${DOMAIN_USED_BY_APP}'"; exit 1; }
    domain_is_used_by_panel "$domain" && { error "Domain '${domain}' is used by ${DOMAIN_USED_BY_PANEL}: the panel has a domain of its own"; exit 1; }

    if [[ -n "$db_new" ]]; then
        _app_create_db_check "$app_type" "$app_user" "$db_new" || exit 1
        db_new_engine="$APP_CREATE_DB_ENGINE"
    fi
    # One elsewhere: what is missing is asked, and it is tried now — nothing
    # of the app exists yet.
    app_db_ready "$app_user" "$php_ver" || exit 1
    if [[ "$app_type" == "laravel" && "$APPDB_AT" == "external" ]]; then db_engine="$APPDB_ENGINE"; fi

    if [[ -n "$octane_server" ]]; then
        octane_port=$(_octane_allocate_port) || {
            error "No free Octane port available in range 8100–8999"
            exit 1
        }
    fi

    local node_ports=""
    if [[ "$app_type" == "node" ]]; then
        if [[ "$NODE_OPT_MODE" == "ssr" ]]; then
            node_ports=$(_node_allocate_ports) || { error "No two free ports in ${NODE_PORT_MIN}–${NODE_PORT_MAX}"; exit 1; }
        fi
        if ! node_is_installed "$NODE_OPT_VERSION"; then
            _node_install_major "$NODE_OPT_VERSION" || exit 1
        fi
        if [[ "$is_rust" == true ]]; then
            rust_install || exit 1
        fi
        if [[ "$is_go" == true ]]; then
            go_install || exit 1
        fi
    fi

    echo ""; info "Creating '${app_user}' ($(if [[ "$is_rust" == true ]]; then echo laravel-rust; elif [[ "$is_go" == true ]]; then echo laravel-go; else echo "$app_type"; fi)${octane_server:+, octane=${octane_server}})..."; echo ""

    local user_pass db_pass webhook_token app_key home url_host
    # A wildcard primary is a valid nginx server_name but not a hostname, so
    # every URL built for the app (APP_URL, webhook) names a concrete tenant.
    url_host=$(domain_url_host "$domain")
    user_pass=$(generate_password 40)
    db_pass=""
    if [[ "$app_type" == "laravel" ]]; then
        db_pass=$(generate_password 40)
        webhook_token=$(generate_token)
        app_key=$(generate_app_key)
    elif [[ "$app_type" == "node" || -n "$php_fw" ]]; then
        webhook_token=$(generate_token)
        app_key=""
        # Laravel Rust reads the same kind of key: base64 of 32 random bytes.
        # So does Laravel Go.
        [[ "$is_rust" == true || "$is_go" == true ]] && app_key=$(generate_app_key)
    else
        # A custom PHP app has a webhook on the server's domain, and nowhere
        # else: nothing answers /cipi/webhook in its vhost.
        webhook_token=""
        if [[ -n "$repository" && "$git_public" != true && -n "$(server_domain)" ]]; then webhook_token=$(generate_token); fi
        app_key=""
    fi
    home="/home/${app_user}"

    # 1. Linux user
    # The membership runs one way only: www-data (nginx, the panel) joins the
    # app's group to read its docroot and connect to its socket. The app user
    # is NOT in www-data — every PHP-FPM socket on the server is group
    # www-data, so that membership let any app run PHP in every other pool
    # and as www-data itself (5.9.0, migration drops it on existing servers).
    step "Creating user..."
    useradd -m -s /bin/bash -G cipi-apps "$app_user"
    app_ssh_apply_default "$app_user"
    echo "${app_user}:${user_pass}" | chpasswd
    chmod 750 "$home"
    usermod -aG "$app_user" www-data
    success "User"

    # 2. Directories
    step "Directories..."
    if [[ "$app_type" == "custom" ]]; then
        mkdir -p "${home}"/{shared,logs,.ssh,.deployer}
        if [[ -z "$repository" ]]; then
            # No repository: the files come over SFTP, later. Until then the
            # domain answers with a Coming soon page — in the folder nginx
            # serves (it used to be written to htdocs/ whatever the docroot,
            # so an app with --docroot=www answered 404), and under a name of
            # its own, so the site that is uploaded replaces it by being there.
            _app_coming_soon_install "$home" "$docroot" "$domain"
        fi
    elif [[ -n "$php_fw" ]]; then
        # shared/ (.env, the uploads, var/log…) is written by the app user once the home is its own, below.
        mkdir -p "${home}"/{shared,logs,.ssh,.deployer,.cipi}
    elif [[ "$app_type" == "laravel" ]]; then
        mkdir -p "${home}"/{shared/storage/{app/public,framework/{cache/data,sessions,views},logs},logs,.ssh,.deployer}
    elif [[ "$is_rust" == true ]]; then
        # shared/.env is written once the database is there, below (step 5).
        mkdir -p "${home}"/{shared/storage/{app,logs},logs,.ssh,.deployer,.cipi}
    elif [[ "$is_go" == true ]]; then
        # The storage/ of Laravel's skeleton: the two disks, the file sessions,
        # the daily logs. shared/.env is written below, as a Laravel Rust app's.
        mkdir -p "${home}"/{shared/storage/{app/{public,private},framework/sessions,logs},logs,.ssh,.deployer,.cipi}
    elif [[ "$app_type" == "node" ]]; then
        mkdir -p "${home}"/{shared,logs,.ssh,.deployer,.cipi}
        # Read at build time (Vite/Next/Astro load .env from the release) and,
        # for SSR, at runtime by cipi-node-run. PORT and HOST are Cipi's.
        cat > "${home}/shared/.env" <<ENV
# ${app_user} — linked into every release as .env
# Build-time variables (VITE_*, NEXT_PUBLIC_*, NUXT_PUBLIC_*, PUBLIC_*) are
# baked into the bundle: redeploy after changing them.
# PORT and HOST are set by Cipi for the blue/green slot and cannot be overridden.
NODE_ENV=production
CIPI_ENV=${env_label}
ENV
    fi
    if [[ "$is_rust" == true ]]; then
        rust_bashrc "$app_user" "$NODE_OPT_VERSION" "$php_ver" > "${home}/.bashrc"
    elif [[ "$is_go" == true ]]; then
        go_bashrc "$app_user" "$NODE_OPT_VERSION" "$php_ver" > "${home}/.bashrc"
    elif [[ "$app_type" == "node" ]]; then
        cat > "${home}/.bashrc" <<BASH
export PATH="${NODE_ROOT}/${NODE_OPT_VERSION}/bin:/usr/local/bin:\$PATH"
alias ll='ls -al'
alias deploy='/usr/bin/php${php_ver} /usr/local/bin/dep deploy -f ${home}/.deployer/deploy.php'
PS1='\[\033[0;32m\]\u\[\033[0m\]@\h:\[\033[0;34m\]\w\[\033[0m\]\$ '
BASH
    elif [[ "$app_type" == "custom" ]]; then
        cat > "${home}/.bashrc" <<BASH
export PATH="/usr/local/bin:\$PATH"
alias ll='ls -al'
alias php='/usr/bin/php${php_ver}'
alias composer='/usr/bin/php${php_ver} /usr/local/bin/composer'
alias deploy='/usr/bin/php${php_ver} /usr/local/bin/dep deploy -f ${home}/.deployer/deploy.php'
PS1='\[\033[0;32m\]\u\[\033[0m\]@\h:\[\033[0;34m\]\w\[\033[0m\]\$ '
BASH
    elif [[ -n "$php_fw" ]]; then
        local fw_alias=""
        [[ "$php_fw" == "symfony" ]] && fw_alias="alias console='php ${home}/current/bin/console'"
        cat > "${home}/.bashrc" <<BASH
export PATH="/usr/local/bin:\$PATH"
alias ll='ls -al'
alias php='/usr/bin/php${php_ver}'
alias composer='/usr/bin/php${php_ver} /usr/local/bin/composer'
${fw_alias}
alias deploy='/usr/bin/php${php_ver} /usr/local/bin/dep deploy -f ${home}/.deployer/deploy.php'
PS1='\[\033[0;32m\]\u\[\033[0m\]@\h:\[\033[0;34m\]\w\[\033[0m\]\$ '
BASH
    else
        cat > "${home}/.bashrc" <<BASH
export PATH="/usr/local/bin:\$PATH"
alias ll='ls -al'
alias php='/usr/bin/php${php_ver}'
alias artisan='php ${home}/current/artisan'
alias composer='/usr/bin/php${php_ver} /usr/local/bin/composer'
alias tinker='artisan tinker'
alias deploy='/usr/bin/php${php_ver} /usr/local/bin/dep deploy -f ${home}/.deployer/deploy.php'
PS1='\[\033[0;32m\]\u\[\033[0m\]@\h:\[\033[0;34m\]\w\[\033[0m\]\$ '
BASH
    fi
    chown -R "${app_user}:${app_user}" "$home"
    ensure_app_logs_permissions "$app_user"
    success "Directories"

    # 3. SSH deploy key + authorized_keys (for Deployer localhost SSH)
    # ~/.ssh must be 700: umask 002 makes mkdir create 775, and sshd StrictModes
    # then rejects pubkey auth ("bad ownership or modes") → password prompt on deploy.
    step "Deploy key..."
    chmod 700 "${home}/.ssh"
    sudo -u "$app_user" ssh-keygen -t ed25519 -C "${app_user}@cipi" -f "${home}/.ssh/id_ed25519" -N "" -q
    local deploy_key; deploy_key=$(cat "${home}/.ssh/id_ed25519.pub")
    echo "$deploy_key" >> "${home}/.ssh/authorized_keys"
    chown "${app_user}:${app_user}" "${home}/.ssh/authorized_keys"
    chmod 600 "${home}/.ssh/authorized_keys"
    source "${CIPI_LIB}/git.sh"
    git_seed_app_known_hosts "${home}/.ssh/known_hosts" "$repository"
    chown "${app_user}:${app_user}" "${home}/.ssh/known_hosts"
    chmod 600 "${home}/.ssh/known_hosts"
    chmod 700 "${home}/.ssh"
    success "Deploy key"

    # 3b. Git provider integration (deploy key, and the webhook of an app that has one)
    if [[ "$git_public" == true ]]; then
        GIT_PROVIDER="" GIT_DEPLOY_KEY_ID="" GIT_WEBHOOK_ID="" GIT_SETUP_KEY_ERROR="" GIT_SETUP_HOOK_ERROR=""
        info "Public repository, read over https — no deploy key and no webhook are registered on it"
    elif [[ "$app_type" == "laravel" || "$app_type" == "node" || -n "$php_fw" ]]; then
        git_setup_repo "$app_user" "$repository" "$url_host" "$webhook_token" "$deploy_key"
    else
        git_setup_repo "$app_user" "$repository" "$url_host" "$webhook_token" "$deploy_key" "$([[ -n "$webhook_token" ]] || echo skip_webhook)"
    fi

    # 3c. Can the app read the repository with that key? Better now than at the
    # first deploy. On a terminal a refused read on a known forge offers to save
    # or replace the forge token and registers the key (git.sh).
    GIT_REPO_ACCESS=""
    if [[ -n "$repository" ]]; then
        # Nobody chose a branch: main when the repository has one, else the
        # branch it calls its default (laravel/rust: 0.x). Asked of the
        # repository, when the key can read it already — before anything is
        # written with the branch in it (.env, apps.json, the recipe, below).
        # When it cannot be read yet, main is assumed and the first deploy
        # asks again (branch_assumed, _deploy_branch_resolve).
        local branch_picked=""
        if [[ "$branch_given" == false ]]; then
            _app_create_branch_pick "$app_user" "$repository" "$branch"
            branch="$APP_BRANCH"; branch_assumed="$APP_BRANCH_ASSUMED"
        fi
        if [[ "$app_type" == "custom" && -z "$webhook_token" ]]; then
            git_verify_repo_access "$app_user" "$repository" "$branch" "$url_host" "" "$deploy_key" "skip_webhook" || true
        else
            git_verify_repo_access "$app_user" "$repository" "$branch" "$url_host" "$webhook_token" "$deploy_key" || true
        fi
        # A repository the saved token could put no key on, and that anybody
        # can read: somebody else's public repository. Read over https from
        # here on — the deploy would otherwise fail at the key — and marked:
        # no webhook can be added to it, so it deploys by hand.
        if [[ "$git_public" != true && -n "${GIT_PROVIDER:-}" && -z "${GIT_DEPLOY_KEY_ID:-}" && -z "${GIT_WEBHOOK_ID:-}" ]] \
            && [[ "$GIT_REPO_ACCESS" == "denied" || ( "$GIT_REPO_ACCESS" == "ok" && "$repository" == https://* ) ]] \
            && git_public_readable "$repository"; then
            warn "The saved ${GIT_PROVIDER} token cannot administer this repository, and anybody can read it: a public repository that is not yours"
            git_public=true
            if [[ "$repository" != "$GIT_PUBLIC_URL" ]]; then
                repository="$GIT_PUBLIC_URL"
                info "Read over https from now on: ${repository}"
                if [[ "$branch_given" == false ]]; then
                    _app_create_branch_pick "$app_user" "$repository" "$branch"
                    branch="$APP_BRANCH"; branch_assumed="$APP_BRANCH_ASSUMED"
                fi
                git_verify_repo_access "$app_user" "$repository" "$branch" || true
            fi
            GIT_PROVIDER="" GIT_SETUP_KEY_ERROR="" GIT_SETUP_HOOK_ERROR=""
            [[ "$app_type" != "custom" ]] || webhook_token=""
        fi
        # The check may have made the repository readable (a token saved at the
        # prompt): what it found out about an assumed branch is used at once.
        if [[ "$branch_assumed" == true && "$GIT_REPO_ACCESS" == "ok" ]]; then
            branch_assumed=false
        elif [[ "$branch_assumed" == true && "$GIT_REPO_ACCESS" == "nobranch" ]]; then
            branch_picked=$(git_branch_pick "$branch") || branch_picked=""
            if [[ -n "$branch_picked" && "$branch_picked" != "$branch" ]]; then
                branch="$branch_picked"; branch_assumed=false; GIT_REPO_ACCESS="ok"
                success "Repository reachable — branch '${branch}' found"
                info "It is the repository's default: no --branch was given, and it has no 'main'"
            fi
        fi
    fi

    # 4. Database
    if [[ "$APPDB_AT" == "sqlite" ]]; then
        step "Database (SQLite)..."
        app_db_sqlite_make "$app_user" "$db_kind" || { error "Could not create $(app_db_sqlite_path "$app_user" "$db_kind")"; exit 1; }
        # "Database <x> / <y>" is what the API reads as a user and a password: no path here.
        success "Database (SQLite: ~/shared/$(app_db_sqlite_path "$app_user" "$db_kind" | cut -d/ -f5-))"
        [[ "$db_server" == true || "${ARG_sqlite:-}" == "true" ]] \
            || info "No database server on this machine: '${app_user}' keeps its data in SQLite. One elsewhere: --db-host= when it is created, or its .env (cipi app env ${app_user})"
    elif [[ "$APPDB_AT" == "external" ]]; then
        success "Database (${APPDB_NAME} on ${APPDB_HOST}:${APPDB_PORT}: nothing is made here)"
    elif [[ "$app_type" == "laravel" ]]; then
        step "Database ($(db_engine_label "$db_engine"))..."
        db_create_database "$db_engine" "$app_user" "$app_user" "$db_pass" \
            || { error "Database create failed"; exit 1; }
        success "Database ($(db_engine_label "$db_engine"))"
    elif [[ -n "$db_new" ]]; then
        _app_create_db_make "$db_new" "$db_new_engine" || { error "Database create failed"; exit 1; }
        db_new_pass="$APP_CREATE_DB_PASS"
    fi

    # 5. Config: .env (Laravel only)
    if [[ "$app_type" == "laravel" ]]; then
        step ".env..."
        local db_env redis_env=""
        if [[ -n "$APPDB_AT" ]]; then
            db_env=$(app_db_laravel_env "$app_user")
        else
            db_env=$(db_laravel_env_block "$db_engine" "$app_user" "$app_user" "$db_pass")
        fi
        # A Valkey of its own (lib/valkey.sh): its own port and password, so
        # no other app can read this one's cache, sessions and queues. The
        # server's shared instance with --valkey=shared, or when an instance
        # cannot be started — the app then works as it did before 5.9.0.
        if [[ "${ARG_valkey:-own}" != "shared" && -f "${CIPI_LIB}/valkey.sh" ]]; then
            # shellcheck source=/dev/null
            source "${CIPI_LIB}/valkey.sh"
            if valkey_available; then
                if valkey_instance_create "$app_user"; then
                    valkey_port="$VALKEY_NEW_PORT"
                    redis_env=$(valkey_env_block "$VALKEY_NEW_PORT" "$VALKEY_NEW_PASS")
                else
                    warn "Could not start a Valkey instance for '${app_user}' — it gets the shared one (later: cipi valkey isolate ${app_user})"
                fi
            fi
        fi
        [[ -n "$redis_env" ]] || redis_env=$(_app_redis_env_block)
        # The cache is in the app's database, beside its data — unless there is
        # no database server on this machine: then each read of it would be a
        # trip to another server, or a lock on the one SQLite file. Redis is
        # here. With a prefix of the app's own: on the shared Valkey two apps
        # with one APP_NAME (a preview has its app's) would read each other's.
        local cache_env="CACHE_STORE=database"
        [[ "$db_server" == true || -z "$redis_env" ]] || cache_env=$(app_db_cache_env "$app_user")
        cat > "${home}/shared/.env" <<ENV
APP_NAME="${app_user}"
APP_ENV=${env_label}
APP_KEY=${app_key}
APP_DEBUG=false
APP_URL=https://${url_host}

LOG_CHANNEL=single
LOG_LEVEL=error

${db_env}

BROADCAST_CONNECTION=log
${cache_env}
SESSION_DRIVER=database
QUEUE_CONNECTION=database${redis_env}

MAIL_MAILER=log

CIPI_WEBHOOK_TOKEN=${webhook_token}
CIPI_APP_USER=${app_user}
CIPI_PHP_VERSION=${php_ver}
CIPI_DEPLOY_BRANCH=${branch}
CIPI_ENV=${env_label}
ENV
        if [[ -n "$octane_server" ]]; then
            cat >> "${home}/shared/.env" <<ENV

OCTANE_SERVER=${octane_server}
OCTANE_HTTPS=true
ENV
        fi
        chown "${app_user}:${app_user}" "${home}/shared/.env"
        chmod 640 "${home}/shared/.env"
        success ".env with DB${redis_env:+, Valkey${valkey_port:+ (own instance, 127.0.0.1:${valkey_port})}} + webhook"
    fi

    # 5b. WordPress / Symfony: shared/ — the .env every release reads, the
    # folders that outlive a release, and (classic WordPress) wp-config.php.
    # Written by the app user, in its own home (app_write, lib/common.sh).
    if [[ -n "$php_fw" ]]; then
        step "shared/..."
        fw_make_shared_dirs "$app_user" "$php_fw" "$docroot"
        if [[ "$php_fw" == "wordpress" ]]; then
            local -a wp_db=("${db_new:-}" "${db_new_pass:-}" "" "$php_ver" "$branch")
            [[ "$APPDB_AT" != "external" ]] || wp_db=("$APPDB_NAME" "$(app_db_env_value "$APPDB_PASS")" "$APPDB_PORT" "$php_ver" "$branch" "$(app_db_env_value "$APPDB_USER")" "$APPDB_HOST")
            fw_wordpress_env "$app_user" "$url_host" "$env_label" "$docroot" "${wp_db[@]}" \
                | app_write "$app_user" "${home}/shared/.env" 640
            if ! fw_wp_reads_dotenv "$docroot"; then
                fw_wordpress_config "$app_user" "$docroot" | app_write "$app_user" "${home}/shared/wp-config.php" 640
            fi
            # `wp` (cipi package install wp-cli) on the live release, from anywhere.
            app_mkdir "$app_user" "${home}/.wp-cli"
            fw_wp_cli_config "$app_user" "$docroot" | app_write "$app_user" "${home}/.wp-cli/config.yml"
            success "shared/: .env$(fw_wp_reads_dotenv "$docroot" || echo ", wp-config.php"), $(fw_shared_dirs "$php_fw" "$docroot" | paste -sd, -)"
        else
            # A Valkey of its own, as a Laravel app gets (lib/valkey.sh); the
            # server's shared one with --valkey=shared or when an instance
            # cannot be started; none on a server without Valkey.
            local sf_vport="" sf_vpass=""
            if [[ "${ARG_valkey:-own}" != "shared" && -f "${CIPI_LIB}/valkey.sh" ]]; then
                # shellcheck source=/dev/null
                source "${CIPI_LIB}/valkey.sh"
                if valkey_available; then
                    if valkey_instance_create "$app_user"; then
                        valkey_port="$VALKEY_NEW_PORT"; sf_vport="$VALKEY_NEW_PORT"; sf_vpass="$VALKEY_NEW_PASS"
                    else
                        warn "Could not start a Valkey instance for '${app_user}' — it gets the shared one"
                    fi
                fi
            fi
            if [[ -z "$sf_vport" ]]; then
                sf_vpass=$(vault_read server.json 2>/dev/null | jq -r '.valkey_password // .redis_password // empty' 2>/dev/null || true)
                [[ -n "$sf_vpass" ]] && sf_vport=6379
            fi
            fw_symfony_env "$app_user" "$url_host" "$env_label" "${db_new_engine:-}" "${db_new:-}" "${db_new_pass:-}" \
                "$php_ver" "$branch" "$sf_vport" "$sf_vpass" "$([[ -n "${db_new:-}" ]] && fw_db_server_version "${db_new_engine:-}")" \
                "$([[ -z "$APPDB_AT" ]] || app_db_url "$app_user")" \
                | app_write "$app_user" "${home}/shared/.env" 640
            success "shared/: .env (the release's .env.local)$([[ -n "${db_new}${APPDB_AT}" ]] && echo " with DATABASE_URL")${sf_vport:+, Valkey${valkey_port:+ (own instance, 127.0.0.1:${valkey_port})}}, $(fw_shared_dirs "$php_fw" "$docroot" | paste -sd, -)"
        fi
    fi

    # 5c. Laravel Rust: shared/.env — the key, the URL and, with the database
    # made above, its DATABASE_URL. Written by the app user, in its own home.
    if [[ "$is_rust" == true ]]; then
        step ".env..."
        local rust_db_url=""
        [[ -n "$db_new" ]] && rust_db_url=$(rust_database_url "$db_new_engine" "$db_new" "$db_new" "$db_new_pass")
        [[ -z "$APPDB_AT" ]] || rust_db_url=$(app_db_url "$app_user")
        rust_env "$app_user" "$url_host" "$env_label" "$app_key" "$rust_db_url" "$rust_ssr" \
            | app_write "$app_user" "${home}/shared/.env" 640
        success ".env$([[ -n "$rust_db_url" ]] && echo " with DATABASE_URL ($(rust_database_feature "$rust_db_url"))")"
    fi

    # 5d. Laravel Go: the same shared/.env, under the names Laravel Go reads.
    if [[ "$is_go" == true ]]; then
        step ".env..."
        local go_db_url=""
        [[ -n "$db_new" ]] && go_db_url=$(go_database_url "$db_new_engine" "$db_new" "$db_new" "$db_new_pass")
        [[ -z "$APPDB_AT" ]] || go_db_url=$(app_db_url "$app_user")
        go_env "$app_user" "$url_host" "$env_label" "$app_key" "$go_db_url" "$go_ssr" "$go_ssr_port" \
            | app_write "$app_user" "${home}/shared/.env" 640
        success ".env$([[ -n "$go_db_url" ]] && echo " with DATABASE_URL ($(go_database_driver "$go_db_url") driver)")"
    fi

    # 6. PHP-FPM pool (Laravel and custom) — skipped for Octane apps
    if [[ -n "$octane_server" ]]; then
        step "PHP-FPM pool..."
        success "Skipped (Octane)"
    elif [[ "$app_type" == "node" ]]; then
        step "Webhook receiver..."
        _node_webhook_install_receiver || { error "Missing ${CIPI_LIB}/cipi-webhook.php"; exit 1; }
        _node_webhook_pool "$app_user" "$php_ver"
        reload_php_fpm "$php_ver"
        success "PHP-FPM ${php_ver} (webhook only)"
    elif [[ -n "$php_fw" ]]; then
        step "PHP-FPM pool..."
        fw_webhook_install_receiver || { error "Missing ${CIPI_LIB}/cipi-webhook.php"; exit 1; }
        _create_fpm_pool "$app_user" "$php_ver" "$php_fw"
        reload_php_fpm "$php_ver"
        success "PHP-FPM ${php_ver} (+ Git webhook)"
    elif [[ "$app_type" == "laravel" ]]; then
        # "laravel": the pool may read Cipi's webhook receiver, which answers
        # this app's pushes on the server's domain when it has no cipi/agent.
        step "PHP-FPM pool..."
        _create_fpm_pool "$app_user" "$php_ver" laravel
        reload_php_fpm "$php_ver"
        success "PHP-FPM ${php_ver}"
    elif [[ "$app_type" == "custom" ]]; then
        # With a webhook the pool may read Cipi's receiver, as a Laravel app's.
        step "PHP-FPM pool..."
        _create_fpm_pool "$app_user" "$php_ver" "${webhook_token:+generic}"
        reload_php_fpm "$php_ver"
        success "PHP-FPM ${php_ver}"
    fi

    # 7. Save config early (needed before nginx so Octane vhost reads octane_port)
    if [[ "$app_type" == "node" ]]; then
        app_save "$app_user" "$(jq -n \
            --arg user "$app_user" --arg domain "$domain" --arg repo "$repository" --arg branch "$branch" \
            --arg env "$env_label" \
            --arg php "$php_ver" --arg wt "$webhook_token" --arg mode "$NODE_OPT_MODE" \
            --arg ver "$NODE_OPT_VERSION" --arg fw "$NODE_OPT_FRAMEWORK" --arg build "$NODE_OPT_BUILD" \
            --arg start "$NODE_OPT_START" --arg output "$NODE_OPT_OUTPUT" --arg health "$NODE_OPT_HEALTH" \
            --arg shared "${NODE_OPT_SHARED:-}" \
            --arg ports "$node_ports" --arg created "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" '
            {user: $user, domain: $domain, aliases: [], repository: $repo, branch: $branch, env: $env, php: $php,
             custom: true, runtime: "node", node_mode: $mode, node_version: $ver, node_build: $build,
             webhook_token: $wt, created_at: $created}
            + (if $fw != "" then {node_framework: $fw} else {} end)
            + (if $mode == "ssr" then {node_start: $start, node_health: $health,
                                        node_ports: ($ports | split(" ") | map(tonumber))}
               else {node_output: $output} end)
            + (if $shared != "" then {node_shared_dirs: $shared} else {} end)')"
        if [[ "$is_rust" == true ]]; then
            # The worker and the scheduler; migrations on deploy only with a
            # database; and an hour for the first release build of every crate.
            app_set_json "$app_user" rust_queue "$rust_queue"
            app_set_json "$app_user" rust_scheduler "$rust_scheduler"
            [[ "$rust_ssr" == true ]] && app_set_json "$app_user" rust_ssr true
            # A string, as deploy-config writes it: app_get reads a JSON false as unset.
            [[ -n "$db_new" || -n "$APPDB_AT" ]] || app_set "$app_user" deploy_migrate "false"
            deploy_timeout_set "$app_user" build 3600 || true
        fi
        if [[ "$is_go" == true ]]; then
            # The worker and the scheduler; migrations on deploy only with a
            # database. The build keeps the time every build has: Go compiles
            # in a minute or two what cargo takes ten for.
            app_set_json "$app_user" go_queue "$go_queue"
            app_set_json "$app_user" go_scheduler "$go_scheduler"
            if [[ "$go_ssr" == true ]]; then
                app_set_json "$app_user" go_ssr true
                app_set_json "$app_user" go_ssr_port "$go_ssr_port"
            fi
            [[ -n "$go_main" ]] && app_set "$app_user" go_main "$go_main"
            [[ -n "$db_new" || -n "$APPDB_AT" ]] || app_set "$app_user" deploy_migrate "false"
        fi
        [[ "$switch_new" == "recreate" ]] && app_set "$app_user" node_switch recreate
        _node_state_write "$app_user"
        _node_webhook_config "$app_user"
    elif [[ -n "$php_fw" ]]; then
        app_save "$app_user" "$(jq -n \
            --arg user "$app_user" --arg domain "$domain" --arg repo "$repository" --arg branch "$branch" \
            --arg env "$env_label" --arg php "$php_ver" --arg fw "$php_fw" --arg docroot "$docroot" \
            --arg wt "$webhook_token" --arg created "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" '
            {user: $user, domain: $domain, aliases: [], repository: $repo, branch: $branch, env: $env, php: $php,
             custom: true, framework: $fw, docroot: $docroot, webhook_token: $wt, created_at: $created}')"
        fw_webhook_config "$app_user"
    elif [[ "$app_type" == "custom" ]]; then
        app_save "$app_user" "$(cat <<JSON
{
    "user": "${app_user}",
    "domain": "${domain}",
    "aliases": [],
    "repository": "${repository}",
    "branch": "${branch}",
    "env": "${env_label}",
    "php": "${php_ver}",
    "custom": true,
    "docroot": "${docroot}",
    "created_at": "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
}
JSON
)"
        if [[ -n "$webhook_token" ]]; then app_set "$app_user" webhook_token "$webhook_token"; fi
    elif [[ -n "$octane_server" ]]; then
        app_save "$app_user" "$(cat <<JSON
{
    "user": "${app_user}",
    "domain": "${domain}",
    "aliases": [],
    "repository": "${repository}",
    "branch": "${branch}",
    "env": "${env_label}",
    "php": "${php_ver}",
    "engine": "${db_engine}",
    "octane": "${octane_server}",
    "octane_port": "${octane_port}",
    "schedule": "on",
    "webhook_token": "${webhook_token}",
    "created_at": "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
}
JSON
)"
    else
        app_save "$app_user" "$(cat <<JSON
{
    "user": "${app_user}",
    "domain": "${domain}",
    "aliases": [],
    "repository": "${repository}",
    "branch": "${branch}",
    "env": "${env_label}",
    "php": "${php_ver}",
    "engine": "${db_engine}",
    "schedule": "on",
    "webhook_token": "${webhook_token}",
    "created_at": "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
}
JSON
)"
    fi
    # Save git integration IDs (if provider was configured)
    if [[ -n "${GIT_PROVIDER:-}" ]]; then
        git_save_app_data "$app_user" "$GIT_PROVIDER" "${GIT_DEPLOY_KEY_ID:-}" "${GIT_WEBHOOK_ID:-}"
    fi
    [[ -n "$node_build" ]] && app_set "$app_user" node_build "$node_build"
    # Somebody else's public repository (--public, or found out above): no
    # webhook on it, deploys by hand.
    [[ "$git_public" == true ]] && app_set_json "$app_user" git_public true
    # main was assumed, the repository could not be asked: the first deploy does.
    [[ "$branch_assumed" == true && -n "$repository" ]] && app_set_json "$app_user" branch_assumed true
    # The database made above is shown as this app's (cipi db list, cipi app
    # show, the panel) and travels with it: one line in its entry.
    [[ -n "$db_new" ]] && _db_link_set "$app_user" "$db_new_engine" "$db_new"
    # SQLite, or a database elsewhere: nothing of this app is on this server's.
    [[ -n "$APPDB_AT" ]] && app_set "$app_user" db_at "$APPDB_AT"
    if [[ -n "$valkey_port" ]]; then
        app_set_json "$app_user" valkey_port "$valkey_port"
    fi
    # Encryption at rest is on (cipi encryption): the new app's home goes onto
    # the volume with the others'. It has no code yet — nothing runs in it.
    if [[ -s "${CIPI_CONFIG}/encryption.json" && -f "${CIPI_LIB}/encryption.sh" ]]; then
        source "${CIPI_LIB}/encryption.sh"; encryption_adopt_app "$app_user" || true
    fi
    # Logs are forwarded (cipi logs forward): the new app's are followed too.
    if [[ -f "${CIPI_CONFIG}/logforward.json" && -f "${CIPI_LIB}/logforward.sh" ]]; then
        source "${CIPI_LIB}/logforward.sh"; logforward_refresh || true
    fi
    log_action "APP CREATED: $app_user domain=$domain env=${env_label} php=$php_ver engine=${db_engine:-none}${db_new:+ db=${db_new}/${db_new_engine}}${APPDB_AT:+ db=${APPDB_AT}} octane=${octane_server:-none}${NODE_OPT_MODE:+ node=${NODE_OPT_MODE}/${NODE_OPT_VERSION}}${node_build:+ build=${node_build}}"

    # Email notification
    local _notify_repo _notify_branch
    _notify_repo="$repository"
    _notify_branch="$branch"
    if [[ "$app_type" == "custom" && -z "$repository" ]]; then
        _notify_repo="(none — SFTP only)"
        _notify_branch="—"
    fi
    cipi_notify \
        "Cipi app created: ${app_user} on $(hostname)" \
        "A new app was created.\n\nServer: $(hostname)\nApp: ${app_user}\nDomain: ${domain}\nPHP: ${php_ver}\nBranch: ${_notify_branch}\nRepository: ${_notify_repo}\nRepository access: ${GIT_REPO_ACCESS:-not checked}\nOctane: ${octane_server:-no}\nBuild: ${node_build:-none}\nTime: $(notify_now)" \
        app_create

    # The PHP files the app runs (cipi php entry). A new Laravel app runs
    # index.php and no other .php under public/ — what Laravel's own
    # deployment guide gives nginx — unless told otherwise (--php-entry=off,
    # or a list); a custom app runs every .php until told (Cipi cannot know
    # its entry files); the other types have no list to set.
    if [[ "$app_type" == "laravel" && -z "$octane_server" ]]; then
        if [[ -z "${ARG_php_entry:-}" || "${ARG_php_entry}" == "true" ]]; then
            app_set "$app_user" php_entry "index.php"
        elif [[ "${ARG_php_entry}" != "off" ]]; then
            app_set "$app_user" php_entry "$php_entry_new"
        fi
    elif [[ "$app_type" == "custom" && -n "$php_entry_new" ]]; then
        app_set "$app_user" php_entry "$php_entry_new"
    fi

    # 8. Nginx vhost
    step "Nginx vhost..."
    if [[ -n "$octane_server" ]]; then
        _ensure_nginx_octane_map
    fi
    if [[ "$app_type" == "custom" ]]; then
        _create_nginx_vhost "$app_user" "$domain" "$php_ver" "" "custom" "$docroot"
    elif [[ "$app_type" == "node" ]]; then
        _create_nginx_vhost "$app_user" "$domain" "$php_ver" ""
    else
        _create_nginx_vhost "$app_user" "$domain" "$php_ver" ""
    fi
    ln -sf "/etc/nginx/sites-available/${app_user}" "/etc/nginx/sites-enabled/${app_user}"
    reload_nginx
    success "Nginx → ${domain}"

    # 9. Supervisor (Laravel only; Octane program when enabled)
    step "Queue worker..."
    echo "" > "/etc/supervisor/conf.d/${app_user}.conf"
    if [[ "$app_type" == "laravel" ]]; then
        _create_supervisor_worker "$app_user" "$php_ver" "default"
        if [[ -n "$octane_server" ]]; then
            declare -f fphp_pin_default >/dev/null 2>&1 || source "${CIPI_LIB}/frankenphp.sh"
            fphp_pin_default "$app_user"
            _create_supervisor_octane "$app_user" "$php_ver" "$octane_port"
            reload_supervisor
            success "Worker + Octane (:${octane_port})"
        else
            reload_supervisor
            success "Worker (default queue)"
        fi
    elif [[ "$php_fw" == "symfony" && ${#sf_workers[@]} -gt 0 ]]; then
        local sf_t
        for sf_t in "${sf_workers[@]}"; do
            _create_supervisor_messenger_worker "$app_user" "$php_ver" "$sf_t"
        done
        reload_supervisor
        success "Messenger worker$([[ ${#sf_workers[@]} -gt 1 ]] && echo s): ${sf_workers[*]} — started by the first deploy"
    elif [[ "$is_rust" == true ]]; then
        reload_supervisor
        success "Blue/green slots on 127.0.0.1:${node_ports/ /, }$([[ "$rust_queue" == true ]] && echo " + queue worker")$([[ "$rust_ssr" == true ]] && echo " + Inertia SSR") — started by the first deploy"
    elif [[ "$is_go" == true ]]; then
        reload_supervisor
        success "Blue/green slots on 127.0.0.1:${node_ports/ /, }$([[ "$go_queue" == true ]] && echo " + queue worker")$([[ "$go_ssr" == true ]] && echo " + Inertia SSR on 127.0.0.1:${go_ssr_port}") — started by the first deploy"
    elif [[ "$app_type" == "node" && "$NODE_OPT_MODE" == "ssr" ]]; then
        reload_supervisor
        success "Blue/green slots on 127.0.0.1:${node_ports/ /, } — started by the first deploy"
    else
        reload_supervisor
        success "Skipped"
    fi

    # 10. Crontab (a custom PHP app: the deploy trigger when it has a webhook, else none)
    step "Crontab..."
    if [[ "$app_type" == "custom" ]]; then
        crontab -u "$app_user" -r 2>/dev/null || true
        if [[ -n "$webhook_token" ]]; then
            app_deploy_trigger_cron_ensure "$app_user"
            success "Deploy trigger"
        else
            success "None"
        fi
    elif [[ "$is_rust" == true ]]; then
        rust_crontab_write "$app_user" "$php_ver"
        if [[ "$rust_scheduler" == true ]]; then success "Scheduler + deploy trigger"; else success "Deploy trigger"; fi
    elif [[ "$is_go" == true ]]; then
        go_crontab_write "$app_user" "$php_ver"
        if [[ "$go_scheduler" == true ]]; then success "Scheduler + deploy trigger"; else success "Deploy trigger"; fi
    elif [[ "$app_type" == "node" ]]; then
        cat <<CRON | crontab -u "$app_user" -
# Cipi deploy trigger (written by the webhook receiver)
* * * * * test -f ${home}/.deploy-trigger && mv -f ${home}/.deploy-trigger ${home}/.deploy-trigger.run && /usr/local/bin/cipi-app-deploy ${app_user} ${php_ver} webhook >/dev/null 2>&1
CRON
        success "Deploy trigger"
    elif [[ -n "$php_fw" ]]; then
        fw_crontab_write "$app_user" "$php_fw" "$php_ver" "$docroot"
        if [[ "$php_fw" == "wordpress" ]]; then success "Deploy trigger + WordPress cron"; else success "Deploy trigger"; fi
    elif [[ "$app_type" == "laravel" ]]; then
        cat <<CRON | crontab -u "$app_user" -
# Laravel Scheduler
* * * * * /usr/bin/php${php_ver} ${home}/current/artisan schedule:run >> /dev/null 2>&1$(schedule_heartbeat "$home")
# Cipi deploy trigger (written by cipi/agent webhook)
* * * * * test -f ${home}/.deploy-trigger && mv -f ${home}/.deploy-trigger ${home}/.deploy-trigger.run && /usr/local/bin/cipi-app-deploy ${app_user} ${php_ver} webhook >/dev/null 2>&1
CRON
        success "Scheduler + deploy trigger"
    fi

    # The shared directories beyond the type's: in apps.json before the recipe,
    # which writes ~/.deployer/shared.json from it.
    [[ -n "$shared_new" ]] && app_set "$app_user" shared_dirs "$shared_new"

    # 11. Deployer config (dedicated template per app type)
    step "Deployer..."
    if [[ -n "$octane_server" ]]; then
        _create_deployer_config_from_template "laravel-octane" "$app_user" "$repository" "$branch" "$php_ver"
    elif [[ "$is_rust" == true ]]; then
        _create_deployer_config_from_template "rust" "$app_user" "$repository" "$branch" "$php_ver"
        _sync_node_build_script "$app_user"
    elif [[ "$is_go" == true ]]; then
        _create_deployer_config_from_template "go" "$app_user" "$repository" "$branch" "$php_ver"
        _sync_node_build_script "$app_user"
    elif [[ "$app_type" == "node" ]]; then
        _create_deployer_config_from_template "node" "$app_user" "$repository" "$branch" "$php_ver"
        _sync_node_build_script "$app_user"
    else
        _create_deployer_config_from_template "$app_type" "$app_user" "$repository" "$branch" "$php_ver"
    fi
    # The recipe runs .deployer/node-build.sh when it exists (Laravel templates).
    [[ -n "$node_build" ]] && _sync_node_build_script "$app_user"
    success "Deployer${node_build:+ + asset build}"

    # 12. Sudoers (worker restart only). lib/sync.sh writes the same for an app
    # it imports: a rule added here goes there too (and in a migration).
    step "Permissions..."
    cat > "/etc/sudoers.d/cipi-${app_user}" <<SUDO
${app_user} ALL=(root) NOPASSWD: /usr/local/bin/cipi-worker restart ${app_user}
${app_user} ALL=(root) NOPASSWD: /usr/local/bin/cipi-worker stop ${app_user}
${app_user} ALL=(root) NOPASSWD: /usr/local/bin/cipi-worker status ${app_user}
${app_user} ALL=(root) NOPASSWD: /usr/local/bin/cipi-app-notify ${app_user} *
${app_user} ALL=(root) NOPASSWD: /usr/local/bin/cipi health postdeploy ${app_user} --auto
${app_user} ALL=(root) NOPASSWD: /usr/local/bin/cipi-scan-manifest ${app_user}
${app_user} ALL=(root) NOPASSWD: /usr/local/bin/cipi-deploy-audit ${app_user} *
${app_user} ALL=(root) NOPASSWD: /usr/local/bin/cipi-cache-clear ${app_user}
${app_user} ALL=(root) NOPASSWD: /usr/local/bin/cipi-cache-clear ${app_user} *
SUDO
    if [[ "$app_type" == "node" ]]; then
        echo "${app_user} ALL=(root) NOPASSWD: /usr/local/bin/cipi-node-switch ${app_user} *" >> "/etc/sudoers.d/cipi-${app_user}"
    fi
    # Laravel Rust: the toolchain rust-toolchain.toml pins, asked of root by the deploy.
    if [[ "$is_rust" == true ]]; then
        echo "${app_user} ALL=(root) NOPASSWD: /usr/local/bin/cipi-rust-toolchain ${app_user} *" >> "/etc/sudoers.d/cipi-${app_user}"
    fi
    chmod 440 "/etc/sudoers.d/cipi-${app_user}"
    success "Permissions"

    # 13. The webhook on the server's domain (cipi server domain): Cipi's
    # receiver for this app, in its own pool. Nothing without a server domain.
    if [[ -n "$webhook_token" && -n "$(server_domain)" ]]; then
        step "Webhook endpoint..."
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/server-domain.sh"
        webhook_endpoint_sync_app "$app_user"
        success "$(app_webhook_url "$app_user")"
    fi

    # Summary
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  ${GREEN}${BOLD}APP CREATED: ${app_user}${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    local server_ip; server_ip=$(server_ip); [[ -n "$server_ip" ]] || server_ip=$(hostname)
    echo -e "  Domain:     ${CYAN}${domain}${NC}"
    echo -e "  IP:         ${CYAN}${server_ip}${NC}"
    echo -e "  Env:        ${CYAN}${env_label}${NC}"
    echo -e "  PHP:        ${CYAN}${php_ver}${NC}"
    if [[ -n "$octane_server" ]]; then
        echo -e "  Runtime:    ${CYAN}Octane (${octane_server}) :${octane_port}${NC}"
    elif [[ "$is_rust" == true ]]; then
        echo -e "  Runtime:    ${CYAN}Laravel Rust — Rust $(rust_version), blue/green on 127.0.0.1:${node_ports/ /, }${NC}  ${DIM}(beta framework: experimental)${NC}"
        echo -e "  Frontend:   ${CYAN}${NODE_OPT_BUILD}${NC}  ${DIM}(Node ${NODE_OPT_VERSION}; skipped without a package.json)${NC}"
        echo -e "  Health:     ${CYAN}${NODE_OPT_HEALTH}${NC}"
        echo -e "  Queue:      ${CYAN}$([[ "$rust_queue" == true ]] && echo "queue:work (Supervisor)" || echo "off")${NC}   Scheduler: ${CYAN}$([[ "$rust_scheduler" == true ]] && echo "schedule:run every minute" || echo "off")${NC}"
    elif [[ "$is_go" == true ]]; then
        echo -e "  Runtime:    ${CYAN}Laravel Go — Go $(go_version), blue/green on 127.0.0.1:${node_ports/ /, }${NC}  ${DIM}(beta framework: experimental)${NC}"
        echo -e "  Frontend:   ${CYAN}${NODE_OPT_BUILD}${NC}  ${DIM}(Node ${NODE_OPT_VERSION}; skipped without a package.json)${NC}"
        echo -e "  Health:     ${CYAN}${NODE_OPT_HEALTH}${NC}"
        echo -e "  Queue:      ${CYAN}$([[ "$go_queue" == true ]] && echo "queue:work (Supervisor)" || echo "off")${NC}   Scheduler: ${CYAN}$([[ "$go_scheduler" == true ]] && echo "schedule:run every minute" || echo "off")${NC}"
    elif [[ "$app_type" == "node" ]]; then
        echo -e "  Runtime:    ${CYAN}Node ${NODE_OPT_VERSION} — ${NODE_OPT_MODE}${NODE_OPT_FRAMEWORK:+ (${NODE_OPT_FRAMEWORK})}${NC}"
        echo -e "  Build:      ${CYAN}${NODE_OPT_BUILD}${NC}"
        if [[ "$NODE_OPT_MODE" == "ssr" ]]; then
            echo -e "  Start:      ${CYAN}${NODE_OPT_START}${NC}  ${DIM}(PORT/HOST set by Cipi)${NC}"
        else
            echo -e "  Output:     ${CYAN}${NODE_OPT_OUTPUT}${NC}"
        fi
    elif [[ -n "$php_fw" ]]; then
        echo -e "  Runtime:    ${CYAN}$(fw_label "$php_fw") — PHP-FPM, zero-downtime releases${NC}"
        echo -e "  Docroot:    ${CYAN}${home}/current${docroot:+/${docroot}}${NC}  ${DIM}($([[ "$php_fw" == wordpress ]] && fw_wp_reads_dotenv "$docroot" && fw_wp_layout_label "$docroot" || echo "the release being served"))${NC}"
    else
        echo -e "  Runtime:    ${CYAN}PHP-FPM${NC}"
    fi
    [[ -n "$node_build" ]] && echo -e "  Build:      ${CYAN}${node_build}${NC}  ${DIM}(every deploy, before the release goes live)${NC}"
    echo -e "  Home:       ${CYAN}${home}${NC}"
    [[ "$app_type" == "custom" ]] && echo -e "  Docroot:    ${CYAN}${home}/htdocs${docroot:+/${docroot}}${NC}  ${DIM}(a custom app is served from htdocs; \"/\" is htdocs itself)${NC}"
    echo ""
    echo -e "  ${BOLD}SSH${NC}         ${CYAN}${app_user}${NC} / ${CYAN}${user_pass}${NC}"
    if id -nG "$app_user" 2>/dev/null | tr ' ' '\n' | grep -qx cipi-nossh; then
        echo -e "              ${YELLOW}Password and SFTP from outside are disabled for new apps${NC} ${DIM}— cipi ssh apps enable ${app_user}${NC}"
        echo -e "              ${DIM}The server's SSH keys (cipi ssh list) already work: ssh ${app_user}@${server_ip:-<server>}${NC}"
    else
        echo -e "              ${DIM}The server's SSH keys (cipi ssh list) work too: ssh ${app_user}@${server_ip:-<server>}${NC}"
    fi
    if [[ -n "${valkey_port:-}" ]]; then
        echo -e "  ${BOLD}Valkey${NC}      ${CYAN}127.0.0.1:${valkey_port}${NC}  ${DIM}(its own instance — REDIS_* in .env)${NC}"
    fi
    if [[ -n "$APPDB_AT" ]]; then
        app_db_summary "$app_user"
        echo ""
    elif [[ "$app_type" == "laravel" ]]; then
        echo -e "  ${BOLD}Database${NC}    ${CYAN}${app_user}${NC} / ${CYAN}${db_pass}${NC}  ${DIM}($(db_engine_label "$db_engine"))${NC}"
        echo ""
        echo -e "  ${BOLD}$(db_engine_label "$db_engine") URL${NC}"
        echo -e "  ${CYAN}$(db_connection_url "$db_engine" "$app_user" "$user_pass" "$server_ip" "$app_user" "$db_pass" "$app_user")${NC}"
        echo ""
    fi
    if [[ -n "$db_new" ]]; then
        echo -e "  ${BOLD}Database${NC}    ${CYAN}${db_new}${NC} / ${CYAN}${db_new_pass}${NC}  ${DIM}($(db_engine_label "$db_new_engine"))${NC}"
        echo -e "              ${DIM}name and user: ${db_new} · host: 127.0.0.1 · port: $(db_engine_port "$db_new_engine") — the password is not shown again (cipi db password ${db_new} sets a new one)${NC}"
        echo ""
    fi
    if [[ -n "$MP_ID" ]]; then
        # The marketplace goes on from here, and says what is next at its end.
        [[ -z "$repository" ]] || _app_summary_git "$app_user" "$url_host" "$webhook_token" "$repository" "$deploy_key" "Secret"
    elif [[ "$app_type" == "custom" ]]; then
        if [[ -n "$repository" ]]; then
            if [[ -n "$webhook_token" || "$git_public" == true ]]; then
                _app_summary_git "$app_user" "$url_host" "$webhook_token" "$repository" "$deploy_key" "Secret"
            elif [[ -n "${GIT_PROVIDER:-}" && -n "${GIT_DEPLOY_KEY_ID:-}" ]]; then
                echo -e "  ${BOLD}Git${NC}         ${GREEN}${GIT_PROVIDER} $(_git_key_word "$GIT_PROVIDER") ✓${NC}"
            else
                _app_summary_key_todo "$app_user" "$repository" "$deploy_key"
                [[ -z "${GIT_PROVIDER:-}" ]] && echo -e "  ${DIM}Tip: cipi git status — save a provider token to auto-configure next time${NC}"
            fi
            if [[ -z "$webhook_token" && "$git_public" != true ]]; then
                echo -e "  ${BOLD}Webhook${NC}     ${YELLOW}none${NC} ${DIM}— a push does not deploy a custom PHP app until the server has a domain${NC}"
            fi
            _app_summary_repo_access "$app_user" "$branch"
            echo ""
            echo -e "  ${BOLD}Next:${NC} cipi deploy ${app_user}"
            echo -e "        cipi ssl install ${app_user}"
        else
            echo -e "  ${BOLD}Deploy${NC}     ${DIM}No Git repository — upload via SFTP to ${home}/htdocs${NC}"
            echo -e "  ${BOLD}Page${NC}       ${DIM}Until then ${domain} shows a Coming soon page (${APP_COMING_SOON_FILE} in the docroot):${NC}"
            echo -e "             ${DIM}your own index.php or index.html takes its place as soon as it is there${NC}"
            echo ""
            echo -e "  ${BOLD}Next:${NC} Upload files to ${CYAN}~/htdocs${NC} (SFTP as ${app_user})"
            echo -e "        cipi ssl install ${app_user}"
            echo -e "  ${DIM}Add a repo later: cipi app edit ${app_user} --repository=<SSH-URL>${NC}"
        fi
    elif [[ "$app_type" == "node" || -n "$php_fw" ]]; then
        _app_summary_git "$app_user" "$url_host" "$webhook_token" "$repository" "$deploy_key" "Secret"
        _app_summary_repo_access "$app_user" "$branch"
        echo ""
        if [[ "$php_fw" == "wordpress" ]]; then
            echo -e "  ${BOLD}Shared${NC}      ${DIM}~/shared/.env — DB, salts, WP_HOME (cipi app env ${app_user}); uploads in ~/shared/$(fw_wp_content_dir "$docroot")/uploads${NC}"
            [[ "$(fw_wp_layout "$docroot")" == "radicle" ]] && echo -e "              ${DIM}Acorn's logs and sessions in ~/shared/storage; its caches are each release's own (acorn optimize at every deploy)${NC}"
            fw_wp_reads_dotenv "$docroot" || echo -e "              ${DIM}~/shared/wp-config.php reads that .env and replaces any wp-config.php of the repository${NC}"
            echo -e "              ${DIM}Plugins, themes and core come from Git (or Composer): wp-admin does not install or update them${NC}"
            if [[ -x /usr/local/bin/wp ]]; then
                echo -e "  ${BOLD}WP-CLI${NC}      ${DIM}wp, as ${app_user}, works on the live release from any folder${NC}"
            else
                echo -e "  ${BOLD}WP-CLI${NC}      ${DIM}cipi package install wp-cli — then wp, as ${app_user}, works on the live release${NC}"
            fi
            echo ""
        elif [[ "$php_fw" == "symfony" ]]; then
            echo -e "  ${BOLD}Shared${NC}      ${DIM}~/shared/.env — each release's .env.local (cipi app env ${app_user}); ~/shared/var/log, ~/shared/var/sessions${NC}"
            echo -e "              ${DIM}APP_SECRET, DEFAULT_URI$([[ -n "${db_new}${APPDB_AT}" ]] && echo ", DATABASE_URL, MESSENGER_TRANSPORT_DSN (the database)")$([[ -n "${sf_vport:-}" ]] && echo ", REDIS_URL"), MAILER_DSN (nothing is sent until you set it)${NC}"
            if [[ ${#sf_workers[@]} -gt 0 ]]; then
                echo -e "  ${BOLD}Workers${NC}     ${DIM}messenger:consume ${sf_workers[*]} — cipi worker list ${app_user}${NC}"
            else
                echo -e "  ${BOLD}Workers${NC}     ${DIM}none yet. With Messenger: cipi worker add ${app_user} --queue=async; with the Scheduler: --queue=scheduler_default${NC}"
            fi
            echo ""
        fi
        if [[ "$is_rust" == true ]]; then
            echo -e "  ${BOLD}Shared${NC}      ${DIM}~/shared/.env — APP_KEY, APP_URL$([[ -n "${db_new}${APPDB_AT}" ]] && echo ", DATABASE_URL") (cipi app env ${app_user}); ~/shared/storage${NC}"
            if [[ -n "$rust_db_url" ]]; then
                local rust_feat; rust_feat=$(rust_database_feature "$rust_db_url")
                if [[ "$rust_feat" == "database-postgres" ]]; then
                    echo -e "  ${BOLD}Cargo.toml${NC}  ${DIM}the binary needs the ${NC}${CYAN}${rust_feat}${NC}${DIM} feature of laravel-rust — Laravel's skeleton has it${NC}"
                else
                    # The skeleton builds PostgreSQL's driver alone; the deploy gives the build the other (rust:driver).
                    echo -e "  ${BOLD}Cargo.toml${NC}  ${DIM}the database is $([[ "$APPDB_AT" == sqlite ]] && echo SQLite || db_engine_label "${db_new_engine:-$APPDB_ENGINE}"): the binary needs the ${NC}${CYAN}${rust_feat}${NC}${DIM} feature of laravel-rust.${NC}"
                    echo -e "              ${DIM}Laravel's skeleton names the PostgreSQL driver only: the deploy adds this one to the build${NC}"
                    echo -e "              ${DIM}(cargo build --features laravel-rust/${rust_feat}). Named in Cargo.toml, it is in your own builds too.${NC}"
                fi
            fi
            echo -e "  ${BOLD}Proxy${NC}       ${DIM}nginx is in front, on this server: middleware.trust_proxies([\"127.0.0.1\"]) in src/app.rs, for https:// URLs and the client's IP${NC}"
            echo ""
            echo -e "  ${BOLD}Next:${NC} cipi deploy ${app_user}      ${DIM}(the first build compiles every crate: several minutes)${NC}"
            echo -e "        cipi ssl install ${app_user}"
            echo -e "  ${DIM}Each deploy starts the new binary beside the old one and switches only once it answers on ${NODE_OPT_HEALTH}.${NC}"
            echo -e "  ${DIM}Commands of the app: cipi app artisan ${app_user} migrate:status — or laravel <command>, as ${app_user}.${NC}"
        elif [[ "$is_go" == true ]]; then
            echo -e "  ${BOLD}Shared${NC}      ${DIM}~/shared/.env — APP_KEY, APP_URL$([[ -n "${db_new}${APPDB_AT}" ]] && echo ", DATABASE_URL") (cipi app env ${app_user}); ~/shared/storage${NC}"
            if [[ -n "$go_db_url" ]]; then
                local go_drv; go_drv=$(go_database_driver "$go_db_url")
                if [[ "$go_drv" == "postgres" ]]; then
                    echo -e "  ${BOLD}Driver${NC}      ${DIM}the binary needs ${NC}${CYAN}${go_drv}.Driver${NC}${DIM} in Options.Drivers (bootstrap/app.go) — Laravel's skeleton has it${NC}"
                else
                    # The skeleton lists PostgreSQL's driver alone, and a driver is Go code: a deploy adds this one to the build.
                    echo -e "  ${BOLD}Driver${NC}      ${DIM}the database is $([[ "$APPDB_AT" == sqlite ]] && echo SQLite || db_engine_label "${db_new_engine:-$APPDB_ENGINE}"): the binary needs ${NC}${CYAN}${go_drv}.Driver${NC}${DIM} in Options.Drivers.${NC}"
                    echo -e "              ${DIM}Laravel's skeleton lists postgres.Driver only: a deploy adds ${go_drv}.Driver to the build${NC}"
                    echo -e "              ${DIM}(in the release, not in the repository) and says so in its log. To make it the${NC}"
                    echo -e "              ${DIM}repository's: import \"go.laravel.com/db/${go_drv}\" in bootstrap/app.go and list ${go_drv}.Driver.${NC}"
                fi
            fi
            echo -e "  ${BOLD}Proxy${NC}       ${DIM}nginx is in front, on this server: m.Proxies = []string{\"127.0.0.1\"} in bootstrap/app.go, for https:// URLs and the client's IP${NC}"
            echo ""
            echo -e "  ${BOLD}Next:${NC} cipi deploy ${app_user}      ${DIM}(the first build downloads every module: a minute or two)${NC}"
            echo -e "        cipi ssl install ${app_user}"
            echo -e "  ${DIM}Each deploy starts the new binary beside the old one and switches only once it answers on ${NODE_OPT_HEALTH}.${NC}"
            echo -e "  ${DIM}Commands of the app: cipi app artisan ${app_user} migrate:status — or laravel <command>, as ${app_user}.${NC}"
        elif [[ -n "$php_fw" ]]; then
            echo -e "  ${BOLD}Next:${NC} cipi deploy ${app_user}"
            echo -e "        cipi ssl install ${app_user}"
            # Bedrock and Radicle keep WordPress itself in /wp.
            [[ "$php_fw" == "wordpress" ]] && echo -e "  ${DIM}After the first deploy: https://${url_host}$(fw_wp_reads_dotenv "$docroot" && echo /wp)/wp-admin/install.php${NC}"
            echo -e "  ${DIM}Each deploy builds a new release beside the live one and switches only once it is complete.${NC}"
        else
            echo -e "  ${BOLD}Next:${NC} cipi app env ${app_user}      ${DIM}(build and runtime variables)${NC}"
            echo -e "        cipi deploy ${app_user}"
            echo -e "        cipi ssl install ${app_user}"
            [[ "$NODE_OPT_MODE" == "ssr" ]] && echo -e "  ${DIM}Each deploy starts the new release beside the old one and switches only once it answers on ${NODE_OPT_HEALTH}.${NC}"
        fi
    elif [[ "$app_type" == "laravel" ]]; then
        _app_summary_git "$app_user" "$url_host" "$webhook_token" "$repository" "$deploy_key" "Token"
        _app_summary_repo_access "$app_user" "$branch"
        echo ""
        # With a server domain the push webhook is Cipi's own: cipi/agent is
        # an extra (health, MCP, the anonymizer), not what a deploy needs.
        local agent_next="composer require cipi/agent  (in your Laravel project)"
        if [[ -n "$(server_domain)" ]]; then
            if [[ -n "$octane_server" ]]; then
                echo -e "  ${BOLD}Next:${NC} composer require laravel/octane  (in your Laravel project)"
                echo -e "        php artisan octane:install --server=frankenphp"
                echo -e "        cipi deploy ${app_user}"
                echo -e "        cipi ssl install ${app_user}"
                echo -e "  ${DIM}Octane starts after the first successful deploy (Supervisor).${NC}"
            else
                echo -e "  ${BOLD}Next:${NC} cipi deploy ${app_user}"
                echo -e "        cipi ssl install ${app_user}"
            fi
            echo -e "  ${DIM}cipi/agent is optional here: pushes are answered on the server's domain. With the agent in the${NC}"
            echo -e "  ${DIM}project (health, MCP, anonymizer) its own webhook takes over at the next cipi deploy.${NC}"
        elif [[ -n "$octane_server" ]]; then
            echo -e "  ${BOLD}Next:${NC} composer require laravel/octane cipi/agent  (in your Laravel project)"
            echo -e "        php artisan octane:install --server=frankenphp"
            echo -e "        cipi deploy ${app_user}"
            echo -e "        cipi ssl install ${app_user}"
            echo -e "  ${DIM}Octane starts after the first successful deploy (Supervisor).${NC}"
        else
            echo -e "  ${BOLD}Next:${NC} ${agent_next}"
            echo -e "        cipi deploy ${app_user}"
            echo -e "        cipi ssl install ${app_user}"
            echo -e "  ${DIM}Without cipi/agent a push does not deploy, unless the server has a domain.${NC}"
        fi
    fi
    # Where the webhook would be better off, for every type: nothing once the
    # server has its domain, nor for an app without a repository.
    if [[ -n "$repository" && "$git_public" != true && -z "$(server_domain)" ]]; then
        echo ""
        server_domain_advice
    fi
    if domain_is_wildcard "$domain"; then
        echo ""
        echo -e "  ${BOLD}Wildcard${NC}    ${DIM}Let's Encrypt issues *.${NC}${DIM} certificates over DNS-01 only:${NC}"
        echo -e "              ${DIM}cipi ssl dns set --provider=cloudflare --token=<TOKEN>${NC}"
        echo -e "              ${DIM}cipi ssl install ${app_user} --dns=cloudflare${NC}"
    fi
    # A name under another app's wildcard: held on HTTPS until this app has a certificate.
    local guard_note; guard_note=$(nginx_wildcard_guard_note "$app_user" 2>&1 || true)
    [[ -n "$guard_note" ]] && { echo ""; printf '%s\n' "$guard_note"; }
    echo ""
    # All of it in one paste, for Cipi for desktop. The SSH password only where
    # it opens something from outside: else the app takes the server's keys.
    APP_CREATE_SSH_PASS="$user_pass"
    if id -nG "$app_user" 2>/dev/null | tr ' ' '\n' | grep -qx cipi-nossh; then APP_CREATE_SSH_PASS=""; fi
    if [[ -z "$MP_ID" ]]; then   # the marketplace has it at its own end
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/link.sh"
        link_offer app "$app_user" "$APP_CREATE_SSH_PASS" "$db_new" "$db_new_engine" "$db_new_pass"
    fi
    echo -e "  ${YELLOW}${BOLD}⚠ SAVE THESE CREDENTIALS — shown only once${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
}

# REDIS_* lines for a new app's .env: the local Valkey, with the password Cipi
# set at install (server.json). Cache, session and queue stay on the database
# until the operator switches them; the credentials are there so that the
# switch is one line, not a hunt for the password. Nothing when the server
# has no Valkey password on record. Starts with a blank line: appended to the
# QUEUE_CONNECTION line of the template.
_app_redis_env_block() {
    local pass
    pass=$(vault_read server.json 2>/dev/null | jq -r '.valkey_password // .redis_password // empty' 2>/dev/null)
    [[ -n "$pass" ]] || return 0
    printf '\n\nREDIS_HOST=127.0.0.1\nREDIS_PASSWORD=%s\nREDIS_PORT=6379' "$pass"
}

# Git lines of the create summary: what the forge took, what it refused and
# why, and what to do about it. Before 5.7.2 a refused webhook fell into the
# "add the deploy key by hand" block, with no word about the webhook.
# Usage: _app_summary_git <app> <url_host> <webhook_token> <repository> <deploy_key> <secret_label>
_app_summary_git() {
    local app="$1" url_host="$2" webhook_token="$3" repository="$4" deploy_key="$5" secret_label="$6"
    # Where a push goes: the server's domain when it has one (Cipi answers
    # there, no cipi/agent needed), else the app's own.
    local hook_url; hook_url=$(app_webhook_url "$app" "$url_host")
    # Somebody else's public repository: nothing of Cipi's is on it.
    if [[ "$(app_get "$app" git_public 2>/dev/null || true)" == "true" ]]; then
        echo -e "  ${BOLD}Git${NC}         ${GREEN}public repository, read over https ✓${NC} ${DIM}(no deploy key needed)${NC}"
        echo -e "  ${BOLD}Webhook${NC}     ${YELLOW}not available${NC} ${DIM}— the repository is not yours: nobody but its owner can add a webhook to it${NC}"
        echo -e "              ${DIM}A push there does not deploy. Deploy by hand: cipi deploy ${app}${NC}"
        return 0
    fi
    if [[ -n "${GIT_PROVIDER:-}" && -n "${GIT_DEPLOY_KEY_ID:-}" && -n "${GIT_WEBHOOK_ID:-}" ]]; then
        echo -e "  ${BOLD}Git${NC}         ${GREEN}${GIT_PROVIDER} auto-configured ✓${NC}"
        echo -e "  ${BOLD}Webhook${NC}     ${CYAN}${hook_url}${NC}"
        return 0
    fi
    if [[ -n "${GIT_PROVIDER:-}" && -n "${GIT_DEPLOY_KEY_ID:-}" ]]; then
        echo -e "  ${BOLD}Git${NC}         ${GREEN}${GIT_PROVIDER} $(_git_key_word "$GIT_PROVIDER") ✓${NC}"
    else
        _app_summary_key_todo "$app" "$repository" "$deploy_key"
    fi
    echo ""
    if [[ -n "${GIT_PROVIDER:-}" ]] && ! _git_provider_webhooks "$GIT_PROVIDER"; then
        echo -e "  ${BOLD}Webhook${NC}     ${DIM}${GIT_PROVIDER} has no HTTP deploy webhook — deploy with: cipi deploy ${app}${NC}"
    elif [[ -n "${GIT_PROVIDER:-}" ]]; then
        echo -e "  ${BOLD}Webhook${NC}     ${RED}not created on ${GIT_PROVIDER}${NC}${GIT_SETUP_HOOK_ERROR:+ — ${GIT_SETUP_HOOK_ERROR}}"
        echo -e "              ${YELLOW}a push will not deploy until it exists${NC} ${DIM}— fix the token, then: cipi git refresh ${app}${NC}"
        echo -e "              ${DIM}or add it by hand: ${hook_url}  (${secret_label}: ${webhook_token})${NC}"
    else
        echo -e "  ${BOLD}Webhook${NC}     ${CYAN}${hook_url}${NC}  ${DIM}(push events)${NC}"
        printf "  ${BOLD}%-11s${NC} ${CYAN}%s${NC}\n" "$secret_label" "$webhook_token"
        echo ""
        echo -e "  ${DIM}Tip: cipi git status — save a provider token to auto-configure next time${NC}"
    fi
}

# The key that is not on the repository yet — on Hub, the token the app has not
# got: Hub has no SSH, and the public key printed there would open nothing.
_app_summary_key_todo() {   # <app> <repository> <deploy key>
    local app="$1" repository="$2" deploy_key="$3"
    if [[ "$(_git_detect_provider "$repository")" == "hub" ]]; then
        if [[ -n "${GIT_PROVIDER:-}" ]]; then
            echo -e "  ${BOLD}Token${NC}       ${RED}not made on hub${NC}${GIT_SETUP_KEY_ERROR:+ — ${GIT_SETUP_KEY_ERROR}}"
        else
            echo -e "  ${BOLD}Token${NC}       ${YELLOW}the app has no deploy token yet — the deploy fails without it${NC}"
        fi
        echo -e "              ${DIM}$(_app_deploy_key_hint "$repository")${NC}"
        echo -e "              ${DIM}then: ${NC}${CYAN}cipi git hub-deploy-token ${app} <token>${NC}"
        return 0
    fi
    if [[ -n "${GIT_PROVIDER:-}" ]]; then
        echo -e "  ${BOLD}Deploy Key${NC}  ${RED}not added on ${GIT_PROVIDER}${NC}${GIT_SETUP_KEY_ERROR:+ — ${GIT_SETUP_KEY_ERROR}}"
        echo -e "              ${YELLOW}add it to the repository before the first deploy — the deploy fails without it${NC}"
    else
        echo -e "  ${BOLD}Deploy Key${NC}  ${YELLOW}add it to the repository before the first deploy — the deploy fails without it${NC}"
    fi
    echo -e "  ${CYAN}${deploy_key}${NC}"
    echo -e "  ${DIM}$(_app_deploy_key_hint "$repository")${NC}"
}

# Where the deploy key goes on the forge of this repository (summary hint).
_app_deploy_key_hint() {
    case "$(_git_detect_provider "${1:-}")" in
        hub)        echo "Hub: the repository → Integrations → Deploy tokens → Create token" ;;
        github)     echo "GitHub: Settings → Deploy keys (read access is enough)" ;;
        gitlab)     echo "GitLab: Settings → Repository → Deploy keys (read access is enough)" ;;
        bitbucket)  echo "Bitbucket: Repository settings → Access keys" ;;
        azure)      echo "Azure DevOps: User settings → SSH public keys" ;;
        origin)     echo "Origin: origin ssh-key add ~/.ssh/id_ed25519.pub (account SSH key)" ;;
        codecommit) echo "CodeCommit: IAM → user → Security credentials → Upload SSH public key" ;;
        *)          echo "GitHub: Settings → Deploy keys · GitLab: Settings → Repository → Deploy keys · Gitea/Forgejo: Settings → Deploy keys" ;;
    esac
}

# One summary line: can the deploy key read the repository? (git_verify_repo_access)
_app_summary_repo_access() {
    local app="$1" branch="${2:-main}"
    case "${GIT_REPO_ACCESS:-}" in
        ok)       echo -e "  ${BOLD}Repository${NC}  ${GREEN}reachable ✓${NC} ${DIM}(branch ${branch})${NC}" ;;
        nobranch) echo -e "  ${BOLD}Repository${NC}  ${YELLOW}reachable, but it has no branch '${branch}'${NC} ${DIM}— cipi app edit ${app} --branch=<name>${NC}"
                  # The name to put there, when the repository says which is its default.
                  [[ -n "${GIT_REMOTE_BRANCHES:-}" ]] && echo -e "              ${DIM}It has: $(git_branches_shown)${NC}" ;;
        denied)   echo -e "  ${BOLD}Repository${NC}  ${RED}not readable with the $(_git_key_word "$(_git_detect_provider "$(app_get "$app" repository)")")${NC} ${DIM}— the first deploy fails until it is; check with: cipi git check ${app}${NC}"
                  # No --branch was given and the repository could not be asked: main for now.
                  [[ "$(app_get "$app" branch_assumed 2>/dev/null || true)" == "true" ]] \
                      && echo -e "              ${DIM}Branch: main for now — the first deploy takes the repository's default if it has no main${NC}" ;;
    esac
    # The [[ … ]] && echo above is the last command when its test is false
    # (a branch somebody chose, no default to show): its 1 was this function's,
    # and under set -e app create stopped there, after the app was made.
    return 0
}

# ── LIST ──────────────────────────────────────────────────────

app_list() {
    local _aj; _aj=$(vault_read apps.json)
    if [[ $(echo "$_aj" | jq 'length') -eq 0 ]]; then
        info "No apps. Create one: cipi app create"; return
    fi
    echo ""
    tbl_start
    tbl_head "" "APP" "DOMAIN" "PHP" "RUNTIME" "CREATED"
    # Every field is emitted non-empty: tab is IFS whitespace, so `read` would
    # fold an empty column into the next one — an app without Octane then read
    # "-" as its Octane server and was listed as octane, with a red dot.
    local a d p c s o nd
    while IFS=$'\t' read -r a d p c s o nd; do
        [[ "$o" == "-" ]] && o=""
        local st="${GREEN}●${NC}"
        if [[ "$nd" == "node-ssr" || "$nd" == "rust" || "$nd" == "go" ]]; then
            supervisorctl status "${a}-node-blue" "${a}-node-green" 2>/dev/null | grep -q RUNNING || st="${RED}●${NC}"
        elif [[ "$nd" == node-* ]]; then
            :
        elif [[ -n "$o" ]]; then
            supervisorctl status "${a}-octane" 2>/dev/null | grep -q RUNNING || st="${RED}●${NC}"
        else
            systemctl is-active --quiet "php${p}-fpm" 2>/dev/null || st="${RED}●${NC}"
        fi
        [[ "$s" == "true" ]] && st="${YELLOW}●${NC}"
        local suffix=""; [[ "$s" == "true" ]] && suffix=" ${YELLOW}(suspended)${NC}"
        local runtime="fpm"; [[ -n "$o" ]] && runtime="octane"; [[ "$nd" == node-* ]] && runtime="$nd"
        [[ "$nd" == fpm-* || "$nd" == "rust" || "$nd" == "go" ]] && runtime="$nd"
        tbl_row "$st" "$a" "$d" "$p" "$runtime" "${c:0:10}${suffix}"
    done < <(echo "$_aj" | jq -r 'to_entries[]|"\(.key)\t\(.value.domain // "-")\t\(.value.php // "-")\t\(.value.created_at // "-")\t\(.value.suspended // "false")\t\(if ((.value.octane // "") | tostring) == "" then "-" else .value.octane end)\t\(if .value.node_framework == "laravel-rust" then "rust" elif .value.node_framework == "laravel-go" then "go" elif .value.runtime == "node" then "node-" + .value.node_mode elif ((.value.framework // "") | test("^(wordpress|symfony)$")) then "fpm-" + .value.framework else "-" end)"')
    tbl_print
    echo ""
}

# ── SHOW ──────────────────────────────────────────────────────

app_show() {
    local app="${1:-}"; [[ -z "$app" ]] && { error "Usage: cipi app show <app>"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }

    local d p b repo wt ca aliases
    d=$(app_get "$app" domain); p=$(app_get "$app" php); b=$(app_get "$app" branch)
    repo=$(app_get "$app" repository)
    wt=$(app_get "$app" webhook_token); ca=$(app_get "$app" created_at)
    aliases=$(vault_read apps.json | jq -r --arg a "$app" '.[$a].aliases//[]|join(", ")')
    [[ -z "$aliases" ]] && aliases="none"

    local is_custom docroot_show
    is_custom=$(app_get "$app" custom)
    docroot_show=$(app_get "$app" docroot)
    echo -e "\n${BOLD}${app}${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    local runtime_show fw_show; runtime_show=$(app_get "$app" runtime); fw_show=$(app_framework "$app")
    if [[ "$(app_get "$app" node_framework)" == "laravel-rust" ]]; then
        printf "  %-14s ${CYAN}%s${NC} ${DIM}(compiled on deploy, blue/green; experimental)${NC}\n" "Type" "Laravel Rust"
        printf "  %-14s ${CYAN}%s${NC}\n" "Queue worker" "$([[ "$(app_get "$app" rust_queue)" == "true" ]] && echo "on (queue:work)" || echo off)"
        printf "  %-14s ${CYAN}%s${NC}\n" "Scheduler" "$([[ "$(app_get "$app" rust_scheduler)" == "true" ]] && echo "on (schedule:run every minute)" || echo off)"
        printf "  %-14s ${CYAN}%s${NC}\n" "Inertia SSR" "$([[ "$(app_get "$app" rust_ssr)" == "true" ]] && echo "on (node bootstrap/ssr/app.js)" || echo off)"
        printf "  %-14s ${CYAN}%s${NC}\n" "Reverb" "$([[ -n "$(app_get "$app" reverb)" ]] && echo "on (127.0.0.1:$(app_get "$app" reverb_port))" || echo off)"
    elif [[ "$(app_get "$app" node_framework)" == "laravel-go" ]]; then
        printf "  %-14s ${CYAN}%s${NC} ${DIM}(compiled on deploy, blue/green; experimental)${NC}\n" "Type" "Laravel Go"
        printf "  %-14s ${CYAN}%s${NC}\n" "Queue worker" "$([[ "$(app_get "$app" go_queue)" == "true" ]] && echo "on (queue:work)" || echo off)"
        printf "  %-14s ${CYAN}%s${NC}\n" "Scheduler" "$([[ "$(app_get "$app" go_scheduler)" == "true" ]] && echo "on (schedule:run every minute)" || echo off)"
        printf "  %-14s ${CYAN}%s${NC}\n" "Main package" "$(m=$(app_get "$app" go_main); echo "${m:-. (the repository root)}")"
        printf "  %-14s ${CYAN}%s${NC}\n" "Inertia SSR" "$([[ "$(app_get "$app" go_ssr)" == "true" ]] && echo "on (node bootstrap/ssr/app.js, 127.0.0.1:$(app_get "$app" go_ssr_port))" || echo off)"
        printf "  %-14s ${CYAN}%s${NC}\n" "Reverb" "$([[ -n "$(app_get "$app" reverb)" ]] && echo "on (127.0.0.1:$(app_get "$app" reverb_port))" || echo off)"
    elif [[ "$runtime_show" == "node" ]]; then
        printf "  %-14s ${CYAN}%s${NC}\n" "Type" "Node — $(app_get "$app" node_mode)$(f=$(app_get "$app" node_framework); [[ -n "$f" ]] && echo " (${f})")"
    elif [[ -n "$fw_show" ]]; then
        declare -f fw_label >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
        printf "  %-14s ${CYAN}%s${NC} ${DIM}(zero-downtime releases)${NC}\n" "Type" "$(fw_label "$fw_show")$([[ "$fw_show" == wordpress ]] && fw_wp_reads_dotenv "$docroot_show" && echo " — $(fw_wp_layout_label "$docroot_show")")"
    elif [[ "$is_custom" == "true" ]]; then
        printf "  %-14s ${CYAN}%s${NC}\n" "Type" "Custom"
    fi
    [[ "$is_custom" == "true" ]] && [[ -n "$docroot_show" ]] && printf "  %-14s ${CYAN}/%s${NC}\n" "Docroot" "$docroot_show"
    printf "  %-14s ${CYAN}%s${NC}\n" "Domain" "$d"
    printf "  %-14s ${CYAN}%s${NC}\n" "Aliases" "$aliases"
    case "$(app_get "$app" www_redirect)" in
        to-root)   printf "  %-14s ${CYAN}%s${NC}\n" "WWW" "force to-root (www → apex)" ;;
        from-root) printf "  %-14s ${CYAN}%s${NC}\n" "WWW" "force from-root (apex → www)" ;;
    esac
    if [[ "$(app_get "$app" force_https)" == "true" ]]; then
        printf "  %-14s ${GREEN}%s${NC}\n" "HTTPS" "forced (http → https)"
    fi
    local routes_show
    routes_show=$(vault_read apps.json | jq -r --arg a "$app" '
        .[$a] as $x |
        (if ($x.redirect.enabled // false) then "Redirect\t\($x.redirect.code // 301) → \($x.redirect.to)" else empty end),
        (if (($x.redirects // []) | length) > 0 then "Paths\t\($x.redirects | length) redirect(s)" else empty end),
        (if (($x.proxies // []) | length) > 0 then "Proxy\t\($x.proxies | map(.prefix) | join(", "))" else empty end)
    ' 2>/dev/null || true)
    if [[ -n "$routes_show" ]]; then
        local rk rv
        while IFS=$'\t' read -r rk rv; do
            printf "  %-14s ${CYAN}%s${NC}\n" "$rk" "$rv"
        done <<< "$routes_show"
    fi
    printf "  %-14s ${CYAN}%s${NC}\n" "Repository" "$repo"
    printf "  %-14s ${CYAN}%s${NC}\n" "Branch" "$b"
    printf "  %-14s ${CYAN}%s${NC}\n" "Environment" "$(app_env_label "$app")"
    printf "  %-14s ${CYAN}%s${NC}\n" "PHP" "$p"
    # The PHP files the app runs (cipi php entry), where there is a list to set.
    if [[ -z "$(php_entry_unavailable "$app")" ]]; then
        local entry_show; entry_show=$(app_php_entry "$app")
        printf "  %-14s ${CYAN}%s${NC}\n" "PHP entry" "$([[ -n "$entry_show" ]] && echo "${entry_show//,/, }  (no other .php runs)" || echo "every .php under the document root  (cipi php entry ${app} index.php)")"
    fi
    local octane_show octane_port_show
    octane_show=$(app_get "$app" octane)
    octane_port_show=$(app_get "$app" octane_port)
    if [[ -n "$octane_show" ]]; then
        printf "  %-14s ${CYAN}%s${NC} ${DIM}(127.0.0.1:%s)${NC}\n" "Runtime" "Octane (${octane_show})" "${octane_port_show:-?}"
    elif [[ "$runtime_show" == "node" ]]; then
        printf "  %-14s ${CYAN}%s${NC}\n" "Runtime" "Node $(app_get "$app" node_version)"
        printf "  %-14s ${CYAN}%s${NC}\n" "Build" "$(app_get "$app" node_build)"
        if [[ "$(app_get "$app" node_mode)" == "ssr" ]]; then
            printf "  %-14s ${CYAN}%s${NC} ${DIM}(blue/green on 127.0.0.1:%s)${NC}\n" "Start" "$(app_get "$app" node_start)" \
                "$(vault_read apps.json | jq -r --arg a "$app" '.[$a].node_ports // [] | map(tostring) | join(", ")')"
            printf "  %-14s ${CYAN}%s${NC}\n" "Health path" "$(app_get "$app" node_health)"
        else
            printf "  %-14s ${CYAN}%s${NC}\n" "Output" "$(app_get "$app" node_output)"
        fi
        [[ -n "$(app_get "$app" node_shared_dirs)" ]] && printf "  %-14s ${CYAN}%s${NC}\n" "Shared dirs" "$(app_get "$app" node_shared_dirs)"
    else
        printf "  %-14s ${CYAN}%s${NC}\n" "Runtime" "PHP-FPM"
    fi
    # Beyond what the type shares (cipi app edit --shared-dirs); a Node app's above.
    [[ -n "$(app_get "$app" shared_dirs)" ]] && printf "  %-14s ${CYAN}%s${NC}\n" "Shared dirs" "$(app_get "$app" shared_dirs)"
    # How a deploy moves to the new release (cipi app edit --switch).
    if [[ "$(app_get "$app" runtime)" == "node" && "$(app_get "$app" node_mode)" == "ssr" ]]; then
        if [[ "$(app_get "$app" node_switch)" == "recreate" ]]; then
            printf "  %-14s ${CYAN}%s${NC} ${DIM}(the serving release stops before the new one starts)${NC}\n" "Switch" "recreate"
        else
            printf "  %-14s ${CYAN}%s${NC}\n" "Switch" "blue/green"
        fi
    fi
    # SQLite, or a database elsewhere (lib/app-db.sh): what its .env says now.
    # shellcheck source=/dev/null
    declare -f app_db_elsewhere >/dev/null 2>&1 || source "${CIPI_LIB}/app-db.sh"
    if app_db_elsewhere "$app"; then
        printf "  %-14s ${CYAN}%s${NC}\n" "Database" "$(app_db_words "$app")"
    elif [[ "$is_custom" != "true" ]]; then
        local eng; eng=$(app_get "$app" engine); [[ -z "$eng" ]] && eng="mariadb"
        printf "  %-14s ${CYAN}%s${NC}\n" "DB engine" "$eng"
    fi
    if [[ "$is_custom" != "true" ]]; then
        local sch; sch=$(app_get "$app" schedule); [[ -z "$sch" ]] && sch="on"
        printf "  %-14s ${CYAN}%s${NC}\n" "Schedule" "$sch"
        if [[ "$(app_get "$app" horizon)" == "true" ]]; then printf "  %-14s ${CYAN}%s${NC}\n" "Queue" "Horizon"
        elif [[ "$(app_get "$app" queue_redis)" == "true" ]]; then printf "  %-14s ${CYAN}%s${NC}\n" "Queue" "Redis"; fi
        local rev; rev=$(app_get "$app" reverb)
        [[ -n "$rev" ]] && printf "  %-14s ${CYAN}%s${NC} ${DIM}(127.0.0.1:%s)${NC}\n" "Reverb" "enabled" "$(app_get "$app" reverb_port)"
        local nb; nb=$(app_get "$app" node_build)
        [[ -n "$nb" ]] && printf "  %-14s ${CYAN}%s${NC}\n" "Node build" "$nb"
        local nv_show; nv_show=$(app_get "$app" node_version)
        if [[ -n "$nv_show" ]]; then
            printf "  %-14s ${CYAN}%s${NC} ${DIM}(pinned)${NC}\n" "Node" "$nv_show"
        elif [[ -n "$nb" ]]; then
            declare -f node_default_major >/dev/null 2>&1 || source "${CIPI_LIB}/node.sh"
            local nd; nd=$(node_default_major)
            printf "  %-14s ${CYAN}%s${NC} ${DIM}(server default)${NC}\n" "Node" "${nd:-system}"
        fi
        [[ "$(app_get "$app" predeploy_snapshot)" == "true" ]] && printf "  %-14s ${CYAN}%s${NC}\n" "DB snapshot" "pre-deploy on"
        local hu; hu=$(app_get "$app" health_url)
        [[ -n "$hu" ]] && printf "  %-14s ${CYAN}%s${NC} ${DIM}(expect %s)${NC}\n" "Health" "$hu" "$(app_get "$app" health_expect)"
        local cloned; cloned=$(app_get "$app" cloned_from)
        [[ -n "$cloned" ]] && printf "  %-14s ${CYAN}%s${NC}\n" "Cloned from" "$cloned"
    fi
    if [[ -n "$fw_show" ]]; then
        local fnb; fnb=$(app_get "$app" node_build)
        [[ -n "$fnb" ]] && printf "  %-14s ${CYAN}%s${NC}\n" "Node build" "$fnb"
        [[ "$(app_get "$app" predeploy_snapshot)" == "true" ]] && printf "  %-14s ${CYAN}%s${NC}\n" "DB snapshot" "pre-deploy on"
    fi
    # Databases linked to the app (cipi db create --app=, cipi db link). The
    # one created with a Laravel app has the app's name and is not repeated.
    local linked_dbs
    linked_dbs=$(vault_read apps.json | jq -r --arg a "$app" '[(.[$a].databases // [])[] | "\(.name) (\(.engine // "mariadb"))"] | join(", ")' 2>/dev/null || true)
    [[ -n "$linked_dbs" ]] && printf "  %-14s ${CYAN}%s${NC}\n" "Databases" "$linked_dbs"
    printf "  %-14s ${CYAN}%s${NC}\n" "Created" "$ca"
    if [[ "$(app_get "$app" suspended)" == "true" ]]; then
        printf "  %-14s ${YELLOW}%s${NC}\n" "Status" "suspended (offline)"
    fi
    if [[ "$(app_get "$app" basic_auth)" == "true" ]]; then
        local ba_users; ba_users=$(cut -d: -f1 "/etc/nginx/cipi-basicauth/${app}.htpasswd" 2>/dev/null | paste -sd, -)
        printf "  %-14s ${GREEN}%s${NC}\n" "Basic Auth" "enabled${ba_users:+ (${ba_users})}"
    fi
    local git_prov; git_prov=$(app_get "$app" git_provider)
    if [[ -n "$git_prov" ]]; then
        local git_dkid; git_dkid=$(app_get "$app" git_deploy_key_id)
        local git_whid; git_whid=$(app_get "$app" git_webhook_id)
        printf "  %-14s ${GREEN}%s${NC} (key:%s hook:%s)\n" "Git" "$git_prov" "${git_dkid:-manual}" "${git_whid:-manual}"
    fi

    local show_webhook; show_webhook=$(app_get "$app" webhook_token)
    if app_is_generic_php "$app" && [[ -n "$repo" ]] && { [[ -z "$show_webhook" ]] || [[ -z "$(app_webhook_url "$app")" ]]; }; then
        declare -f _webhook_unavailable >/dev/null 2>&1 || source "${CIPI_LIB}/server-domain.sh"
        echo -e "\n  ${BOLD}Webhook${NC}  ${DIM}none — $(_webhook_unavailable "$app")${NC}"
    elif [[ -n "$show_webhook" ]]; then
        if [[ "$(app_get "$app" git_public)" == "true" ]]; then
            echo -e "\n  ${BOLD}Webhook${NC}  ${DIM}not available — a public repository that is not yours: cipi deploy ${app}${NC}"
        else
            echo -e "\n  ${BOLD}Webhook${NC}  ${CYAN}$(app_webhook_url "$app")${NC}  ${DIM}automatic deploys $(app_webhook_auto_on "$app" && echo on || echo off) — cipi app webhook show ${app}${NC}"
        fi
    fi
    if [[ -n "$(app_get "$app" marketplace)" ]]; then
        echo -e "\n  ${BOLD}Marketplace${NC}  ${CYAN}$(app_get "$app" marketplace)${NC}  ${DIM}$([[ -z "$(app_get "$app" marketplace_login)" ]] || echo "administrator $(app_get "$app" marketplace_login): cipi marketplace password ${app} — ")updates: cipi marketplace update ${app}${NC}"
    fi
    if [[ -n "$(app_get "$app" preview_of)" ]]; then
        echo -e "\n  ${BOLD}Preview${NC}  of ${CYAN}$(app_get "$app" preview_of)${NC}, branch ${CYAN}${b}${NC}  ${DIM}— removed when the branch is deleted (cipi preview list)${NC}"
    fi

    if [[ -f "/home/${app}/.ssh/id_ed25519.pub" ]]; then
        echo -e "\n  ${BOLD}Deploy Key${NC}\n  ${CYAN}$(app_read "$app" "/home/${app}/.ssh/id_ed25519.pub" || true)${NC}"
    fi
    if [[ "$is_custom" != "true" || "$runtime_show" == "node" || -n "$fw_show" ]] && [[ -L "/home/${app}/current" ]]; then
        echo -e "\n  ${BOLD}Release${NC}  ${CYAN}$(readlink -f "/home/${app}/current" | xargs basename)${NC}"
    fi
    echo -e "\n  ${BOLD}Workers${NC}"
    local workers
    workers=$(supervisorctl status 2>/dev/null | grep "^${app}-worker-" || true)
    if [[ -n "$workers" ]]; then
        echo "$workers" | sed 's/^/  /'
    else
        echo "  none"
    fi
    if [[ -n "$octane_show" ]]; then
        echo -e "\n  ${BOLD}Octane${NC}"
        local octane_st
        octane_st=$(supervisorctl status "${app}-octane" 2>/dev/null || true)
        if [[ -n "$octane_st" ]]; then
            echo "$octane_st" | sed 's/^/  /'
        else
            echo "  not configured"
        fi
    fi
    if [[ -n "$(app_get "$app" reverb)" ]]; then
        echo -e "\n  ${BOLD}Reverb${NC}"
        supervisorctl status "${app}-reverb" 2>/dev/null | sed 's/^/  /' || echo "  not running"
    fi
    if [[ "$(app_get "$app" horizon)" == "true" ]]; then
        echo -e "\n  ${BOLD}Horizon${NC}"
        supervisorctl status "${app}-horizon" 2>/dev/null | sed 's/^/  /' || echo "  not running"
    fi
    echo ""
}

# Change primary domain; the previous primary becomes an alias.
# Returns 0 on success, 1 on error, 2 if the domain is unchanged.
_app_change_domain() {
    local app="$1" new_domain="$2"
    local old_domain php_ver had_ssl=false repo

    old_domain=$(app_get "$app" domain)
    [[ "$new_domain" == "$old_domain" ]] && return 2

    validate_domain_or_wildcard "$new_domain" || { error "Invalid domain '${new_domain}'"; return 1; }
    domain_is_used_by_panel "$new_domain" && {
        error "Domain '${new_domain}' is used by ${DOMAIN_USED_BY_PANEL}: the panel has a domain of its own"
        return 1
    }
    domain_is_used_by_other_app "$new_domain" "$app" && {
        error "Domain '${new_domain}' is already used by app '${DOMAIN_USED_BY_APP}'"
        return 1
    }

    [[ -d "/etc/letsencrypt/live/$(domain_cert_name "$old_domain")" ]] && had_ssl=true

    step "Domain ${old_domain} → ${new_domain}..."

    vault_read apps.json | jq \
        --arg a "$app" --arg old "$old_domain" --arg new "$new_domain" \
        '.[$a].domain = $new
         | .[$a].aliases = (
             (.[$a].aliases // [])
             | map(select(. != $new))
             | if (index($old) != null) then . else . + [$old] end
             | unique
           )
         | .[$a].www_redirect = ""' | vault_write apps.json
    ensure_apps_json_api_access

    php_ver=$(app_get "$app" php)
    _create_nginx_vhost "$app" "$new_domain" "$php_ver"
    reload_nginx || return 1

    if [[ -f "/home/${app}/shared/.env" ]]; then
        local new_host; new_host=$(domain_url_host "$new_domain")
        app_sed "$app" "/home/${app}/shared/.env" "s|^APP_URL=.*|APP_URL=https://${new_host}|" 2>/dev/null || true
        # WordPress and Symfony name the site in variables of their own: left
        # on the old domain, WordPress kept redirecting every request to it.
        case "$(app_framework "$app")" in
            wordpress)
                app_sed "$app" "/home/${app}/shared/.env" \
                    -e "s|^WP_HOME=.*|WP_HOME=https://${new_host}|" \
                    -e "s|^WP_SITEURL=https\{0,1\}://[^/]*|WP_SITEURL=https://${new_host}|" 2>/dev/null || true ;;
            symfony)
                app_sed "$app" "/home/${app}/shared/.env" "s|^DEFAULT_URI=.*|DEFAULT_URI=https://${new_host}|" 2>/dev/null || true ;;
        esac
    fi

    repo=$(app_get "$app" repository)
    if [[ -n "$repo" ]]; then
        source "${CIPI_LIB}/git.sh"
        git_update_webhook_domain "$app" "$(domain_url_host "$new_domain")" "$repo"
    fi

    if app_custom_cert_active "$app"; then
        # A certificate of the operator's own is theirs to replace: it stays,
        # and whether it is valid for the new name is said.
        local cfiles; cfiles=$(app_tls_files "$app") || cfiles=""
        if [[ -n "$cfiles" ]] && cert_file_names "${cfiles%%$'\t'*}" | cert_names_cover "$new_domain"; then
            info "The certificate of your own on '${app}' is valid for ${new_domain} too: nothing to do"
        else
            warn "The certificate of your own on '${app}' is not valid for ${new_domain}: install one that is — cipi ssl custom ${app} --cert=… --key=…"
        fi
    elif [[ "$had_ssl" == true ]] && domain_is_wildcard "$new_domain" && [[ -z "$(app_get "$app" ssl_dns_provider)" ]]; then
        # HTTP-01 cannot validate a wildcard, so reissuing here would only fail:
        # the old certificate is left in place until DNS-01 replaces it. An app
        # already on DNS-01 is reissued below, the same way.
        warn "'${new_domain}' is a wildcard — reissue over DNS-01: cipi ssl install ${app} --dns=cloudflare"
    elif [[ "$had_ssl" == true ]]; then
        step "Reissuing SSL certificate..."
        certbot delete --cert-name "$(domain_cert_name "$old_domain")" --non-interactive 2>/dev/null || true
        source "${CIPI_LIB}/ssl.sh"
        _ssl_install "$app" || warn "SSL reinstall failed — run: cipi ssl install ${app}"
    else
        info "Run: cipi ssl install ${app}  (after DNS for ${new_domain} is ready)"
    fi

    # REVERB_HOST and VITE_REVERB_HOST named the old domain, so a Reverb app
    # would keep pointing browsers (and its own broadcaster) at it.
    if [[ -n "$(app_get "$app" reverb)" ]]; then
        _reverb_sync_env "$app"
    fi

    success "Domain → ${new_domain} (${old_domain} is now an alias)"
    nginx_wildcard_guard_note "$app"
    return 0
}

# ── EDIT ──────────────────────────────────────────────────────

# Point an app at another git branch: apps.json, the Deployer recipe and what
# the webhook reads (CIPI_DEPLOY_BRANCH in .env, or the Node webhook config).
# `cipi app edit --branch` and `cipi yml apply` (deploy.branch) both go
# through here, so the two paths cannot drift. The caller validates the name
# and says what happened.
app_branch_set() {
    local app="$1" branch="$2" safe_branch
    app_set "$app" branch "$branch"
    # Chosen now, whoever chose: nothing is left for the first deploy to find out.
    [[ "$(app_get "$app" branch_assumed 2>/dev/null || true)" == "true" ]] && app_unset "$app" branch_assumed
    safe_branch=$(printf '%s' "$branch" | sed 's/[&|\\\/]/\\&/g')
    app_sed "$app" "/home/${app}/.deployer/deploy.php" "s|set('branch', '.*')|set('branch', '${safe_branch}')|"
    if [[ "$(app_get "$app" runtime)" == "node" ]]; then
        # shellcheck source=/dev/null
        declare -f _node_webhook_config >/dev/null 2>&1 || source "${CIPI_LIB}/node.sh"
        _node_webhook_config "$app"
    elif [[ -n "$(app_framework "$app")" ]]; then
        # WordPress, Symfony: Cipi's receiver reads it from ~/.cipi/webhook.json.
        declare -f fw_webhook_config >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
        fw_webhook_config "$app"
    else
        # The webhook of cipi/agent reads the branch from .env.
        app_env_set_deploy_branch "$app" "$branch"
        # Cipi's own receiver — a Laravel app on the server's domain — reads
        # it from ~/.cipi/webhook.json. An app whose webhook is cipi/agent's
        # has no such file.
        if [[ -f "/home/${app}/.cipi/webhook.json" ]]; then app_webhook_config_write "$app" || true; fi
    fi
}

app_edit() {
    local app="${1:-}"; shift || true
    [[ -z "$app" ]] && { error "Usage: cipi app edit <app> [--domain=D] [--php=X.Y] [--branch=B] [--env=LABEL] [--repository=URL] [--public|--no-public] [--node-build=CMD|--no-node-build] [--predeploy-snapshot|--no-predeploy-snapshot]"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    # --force is read below (php_ext_pending_refuse). parse_args only adds:
    # a --force left by the command that called this one must not count.
    unset ARG_force 2>/dev/null || true
    parse_args "$@"
    local changed=false cur_php domain_change_from="" repo_changed=false
    cur_php=$(app_get "$app" php)

    # Asked before anything is changed, so that a refusal does not leave a
    # --domain given in the same command already applied: the new PHP is
    # still waiting for extensions (php_ext_pending). Not for a Node app,
    # whose PHP only runs Deployer and the webhook receiver.
    if [[ -n "${ARG_php:-}" && "${ARG_php}" != "$cur_php" && "$(app_get "$app" runtime)" != "node" ]]; then
        php_ext_pending_refuse "${ARG_php}" "To use ${ARG_php} anyway: cipi app edit ${app} --php=${ARG_php} --force" || exit 1
    fi

    # An Octane app answers on the PHP inside its FrankenPHP build, and that
    # build moves with the app (5.17.0): the one that carries the new PHP is
    # looked for now — on this server, then in the release GitHub publishes —
    # and --php is refused when there is none, instead of leaving the requests
    # on one PHP and Composer, artisan, cron and the workers on another.
    # --force moves the rest alone, as every --php did before. Not when
    # `cipi frankenphp php` calls: it has settled the build already. Not for
    # an app without a pinned build: nothing answers on any PHP yet.
    local fphp_target=""
    if [[ -n "${ARG_php:-}" && "${ARG_php}" != "$cur_php" && "$(app_get "$app" octane)" == "frankenphp" && -z "${CIPI_FPHP_SWITCHING:-}" ]]; then
        declare -f fphp_build_for_php >/dev/null 2>&1 || source "${CIPI_LIB}/frankenphp.sh"
        if [[ -n "$(fphp_app_build "$app")" ]]; then
            validate_php_version "${ARG_php}" || { error "Invalid PHP: ${ARG_php}"; exit 1; }
            php_is_installed "${ARG_php}" || { error "PHP ${ARG_php} not installed. Run: cipi php install ${ARG_php}"; exit 1; }
            if ! fphp_target=$(fphp_build_for_php "$app" "${ARG_php}"); then
                fphp_target=""
                if [[ "${ARG_force:-}" == "true" ]]; then
                    warn "--force: Composer, artisan, cron and the workers move to PHP ${ARG_php}; Octane keeps answering on the PHP of its build"
                else
                    echo "  Nothing was changed. Everything but Octane, on purpose: cipi app edit ${app} --php=${ARG_php} --force" >&2
                    exit 1
                fi
            fi
        fi
    fi

    if [[ -n "${ARG_domain:-}" ]]; then
        domain_change_from=$(app_get "$app" domain)
        _app_change_domain "$app" "${ARG_domain}"
        local domain_rc=$?
        if [[ "$domain_rc" -eq 0 ]]; then
            if [[ "$(app_get "$app" runtime)" == "node" ]]; then
                # shellcheck source=/dev/null
                source "${CIPI_LIB}/node.sh"
                _node_state_write "$app"
                # Laravel Rust answers for the host of APP_URL only, and reads
                # it when it starts: restarted on the idle slot, with no downtime.
                # Laravel Go the same.
                if [[ -n "$(app_binary_kind "$app")" && -e "/home/${app}/current" ]]; then
                    step "Restarting '${app}' on the new APP_URL..."
                    if _node_switch "$app" current >/dev/null 2>&1; then success "Restarted"
                    else warn "Could not restart '${app}' — run: cipi node restart ${app}"; fi
                fi
            fi
            changed=true
        elif [[ "$domain_rc" -eq 2 ]]; then
            info "Domain already '${ARG_domain}'"
        else
            exit 1
        fi
    fi

    if [[ -n "${ARG_php:-}" ]]; then
        local np="${ARG_php}"
        if [[ "$np" == "$cur_php" ]]; then
            info "PHP already '${np}'"
        else
            validate_php_version "$np" || { error "Invalid PHP: $np"; exit 1; }
            php_is_installed "$np" || { error "PHP $np not installed. Run: cipi php install $np"; exit 1; }
            if [[ -n "$fphp_target" && "$fphp_target" != "$(fphp_app_build "$app")" ]]; then
                # Octane first: it restarts on the build that carries ${np}, has
                # to answer, and is put back on its build when it does not —
                # with the rest of the app still on ${cur_php}.
                if ! fphp_activate "$app" "$fphp_target"; then
                    error "PHP not changed: '${app}' stays on ${cur_php}"
                    exit 1
                fi
            fi
            step "PHP ${cur_php} → ${np}..."
            if [[ -n "$(app_get "$app" octane)" ]]; then
                # Octane apps have no FPM pool — only CLI paths in supervisor/cron/deployer
                rm -f "/etc/php/${cur_php}/fpm/pool.d/${app}.conf" 2>/dev/null || true
            elif [[ "$(app_get "$app" runtime)" == "node" ]]; then
                # shellcheck source=/dev/null
                source "${CIPI_LIB}/node.sh"
                rm -f "/etc/php/${cur_php}/fpm/pool.d/${app}.conf"
                _node_webhook_pool "$app" "$np"; reload_php_fpm "$cur_php"; reload_php_fpm "$np"
            else
                rm -f "/etc/php/${cur_php}/fpm/pool.d/${app}.conf"
                _create_fpm_pool "$app" "$np"; reload_php_fpm "$cur_php"; reload_php_fpm "$np"
            fi
            sed -i "s|/usr/bin/php[0-9]\.[0-9]|/usr/bin/php${np}|g" "/etc/supervisor/conf.d/${app}.conf" 2>/dev/null
            reload_supervisor
            # An app with no crontab: crontab -l fails, and under pipefail the
            # whole pipeline did too, before anything after it ran.
            local cron_now=""
            if cron_now=$(crontab -u "$app" -l 2>/dev/null); then
                sed "s|php${cur_php}|php${np}|g" <<< "$cron_now" | crontab -u "$app" -
            fi
            # The app's own files, edited as the app user (app_as in common.sh).
            _app_own_check "$app" "/home/${app}/.bashrc"; _app_own_check "$app" "/home/${app}/.deployer/deploy.php"
            app_as "$app" sed -i "s|php${cur_php}|php${np}|g" "/home/${app}/.bashrc" "/home/${app}/.deployer/deploy.php" 2>/dev/null < /dev/null
            # Into a variable first: a grep that stops at its first match can
            # leave the reader's pipe closed, and pipefail then calls that "no match".
            local dp_now=""
            dp_now=$(app_read "$app" "/home/${app}/.deployer/deploy.php") || dp_now=""
            if ! grep -q "bin/composer" <<< "$dp_now"; then
                app_sed "$app" "/home/${app}/.deployer/deploy.php" "/set('bin\/php'/a set('bin/composer', '/usr/bin/php${np} /usr/local/bin/composer');" 2>/dev/null
            fi
            # A custom app has none (a WordPress installed on one, say).
            if [[ -f "/home/${app}/shared/.env" ]]; then
                app_sed "$app" "/home/${app}/shared/.env" "s|^CIPI_PHP_VERSION=.*|CIPI_PHP_VERSION=${np}|"
            fi
            app_set "$app" php "$np"; success "PHP → $np"; changed=true
            if [[ -n "$(app_get "$app" octane)" ]]; then
                # The PHP that answers requests is the one inside the FrankenPHP
                # build: say so when it is not the one the app just moved to.
                declare -f fphp_app_build >/dev/null 2>&1 || source "${CIPI_LIB}/frankenphp.sh"
                local fb; fb=$(fphp_app_build "$app")
                if [[ -n "$fb" && "$(fphp_minor "$(fphp_meta "$fb" php)")" != "$np" ]]; then
                    warn "Octane still answers on PHP $(fphp_meta "$fb" php) (FrankenPHP build ${fb}). One PHP for the whole app: $(fphp_mismatch_fix "$app" | cut -f1)"
                fi
            elif [[ -n "$(app_jit_mode "$app")" && "$(app_get "$app" runtime)" != "node" ]]; then
                # The old version's FPM no longer serves an app with JIT.
                if [[ -n "$(jit_fpm_global_sync "$cur_php")" ]]; then reload_php_fpm "$cur_php" || true; fi
            fi
        fi
    fi
    if [[ -n "${ARG_branch:-}" ]]; then
        local cur_branch; cur_branch=$(app_get "$app" branch)
        if [[ "${ARG_branch}" == "$cur_branch" ]]; then
            info "Branch already '${ARG_branch}'"
        else
            validate_git_branch "${ARG_branch}" || { error "Invalid branch name '${ARG_branch}'"; exit 1; }
            app_branch_set "$app" "${ARG_branch}"
            success "Branch → ${ARG_branch}"; changed=true; repo_changed=true
        fi
    fi
    if [[ -n "${ARG_env:-}" ]]; then
        [[ "${ARG_env}" == "true" ]] && { error "--env needs a value: --env=staging"; exit 1; }
        local cur_env; cur_env=$(app_env_label "$app")
        if [[ "${ARG_env}" == "$cur_env" ]]; then
            info "Environment already '${ARG_env}'"
        else
            validate_env_label "${ARG_env}" || { error "Invalid --env '${ARG_env}'. ${ENV_LABEL_HELP}"; exit 1; }
            app_set "$app" env "${ARG_env}"
            # The post-deploy runner reads CIPI_ENV from .env; Laravel reads APP_ENV.
            app_env_set_environment "$app" "${ARG_env}"
            success "Env → ${ARG_env}"; changed=true
            info "Deploys now read cipi-${ARG_env}.yml before cipi.yml (cipi yml auto ${app} status)"
        fi
    fi
    # --public: a public repository that is not yours (lib/git.sh) — the one
    # given, or the one the app has: read over https, no deploy key and no
    # webhook of Cipi's on it, deploys by hand. --no-public takes the mark off
    # and registers key and webhook again (the repository became yours).
    local make_public=false
    if [[ "${ARG_public:-}" == "true" ]]; then
        source "${CIPI_LIB}/git.sh"
        local pub_repo="${ARG_repository:-$(app_get "$app" repository)}"
        [[ -n "$pub_repo" ]] || { error "--public is for an app with a repository: --repository=https://…"; exit 1; }
        validate_git_repository "$pub_repo" || { error "Invalid repository URL '${pub_repo}'"; exit 1; }
        if ! git_public_readable "$pub_repo"; then
            error "'${pub_repo}' cannot be read without a key: it is not a public repository, or it cannot be reached from here"
            exit 1
        fi
        ARG_repository="$GIT_PUBLIC_URL"; make_public=true
    fi
    if [[ "${ARG_no_public:-}" == "true" && "$(app_get "$app" git_public)" == "true" ]]; then
        source "${CIPI_LIB}/git.sh"
        app_unset "$app" git_public
        local np_key=""
        [[ -f "/home/${app}/.ssh/id_ed25519.pub" ]] && np_key=$(app_read "$app" "/home/${app}/.ssh/id_ed25519.pub" || true)
        if [[ -n "$np_key" && -z "${ARG_repository:-}" ]]; then
            git_setup_repo "$app" "$(app_get "$app" repository)" "$(app_get "$app" domain)" "$(app_get "$app" webhook_token)" "$np_key"
            [[ -n "${GIT_PROVIDER:-}" ]] && git_save_app_data "$app" "$GIT_PROVIDER" "${GIT_DEPLOY_KEY_ID:-}" "${GIT_WEBHOOK_ID:-}"
        fi
        success "The repository is no longer marked as somebody else's"; changed=true
    fi
    if [[ -n "${ARG_repository:-}" ]]; then
        validate_git_repository "${ARG_repository}" || { error "Invalid repository URL '${ARG_repository}'"; exit 1; }
        local old_repo; old_repo=$(app_get "$app" repository)
        if [[ "${ARG_repository}" == "$old_repo" ]]; then
            if [[ "$make_public" == true && "$(app_get "$app" git_public)" != "true" ]]; then
                git_cleanup_repo "$app" "$old_repo"
                git_clear_app_data "$app"
                app_set_json "$app" git_public true
                success "Public repository, not yours: no deploy key and no webhook on it — deploy with: cipi deploy ${app}"; changed=true
            else
                info "Repository already '${ARG_repository}'"
            fi
        else
            app_set "$app" repository "${ARG_repository}"
            local safe_repo; safe_repo=$(printf '%s' "${ARG_repository}" | sed 's/[&|\\\/]/\\&/g')
            app_sed "$app" "/home/${app}/.deployer/deploy.php" "s|set('repository', '.*')|set('repository', '${safe_repo}')|"

            # Migrate git provider integration only when the URL actually changes
            source "${CIPI_LIB}/git.sh"
            git_cleanup_repo "$app" "$old_repo"
            git_clear_app_data "$app"
            local pub_key=""
            [[ -f "/home/${app}/.ssh/id_ed25519.pub" ]] && pub_key=$(app_read "$app" "/home/${app}/.ssh/id_ed25519.pub" || true)
            local wt; wt=$(app_get "$app" webhook_token)
            local d; d=$(app_get "$app" domain)
            if [[ "$make_public" == true ]]; then
                app_set_json "$app" git_public true
                info "Public repository, not yours: read over https — no deploy key and no webhook on it; deploy with: cipi deploy ${app}"
            else
                # A repository of one's own again: the mark of the one before goes.
                [[ "$(app_get "$app" git_public)" == "true" ]] && app_unset "$app" git_public
                # The first repository of a custom PHP app: the webhook it
                # would have had if it had been made with it (cipi app create).
                # The endpoint and the deploy trigger follow, below.
                if [[ -z "$old_repo" && -z "$wt" && -n "$(server_domain)" ]] && app_is_generic_php "$app"; then
                    wt=$(generate_token)
                    app_set "$app" webhook_token "$wt"
                fi
                if [[ -n "$pub_key" ]]; then
                    git_setup_repo "$app" "${ARG_repository}" "$d" "$wt" "$pub_key"
                    if [[ -n "${GIT_PROVIDER:-}" ]]; then
                        git_save_app_data "$app" "$GIT_PROVIDER" "${GIT_DEPLOY_KEY_ID:-}" "${GIT_WEBHOOK_ID:-}"
                    fi
                fi
            fi

            success "Repository updated"; changed=true; repo_changed=true
        fi
    fi
    # A new repository or branch: can the deploy key read it? On a terminal a
    # refused read on a known forge offers to save or replace the token and
    # registers the key (git.sh).
    if [[ "$repo_changed" == true ]]; then
        local cur_repo cur_branch
        cur_repo=$(app_get "$app" repository); cur_branch=$(app_get "$app" branch)
        if [[ -n "$cur_repo" ]]; then
            declare -f git_verify_repo_access >/dev/null 2>&1 || source "${CIPI_LIB}/git.sh"
            local pk="" skip=""
            [[ -f "/home/${app}/.ssh/id_ed25519.pub" ]] && pk=$(app_read "$app" "/home/${app}/.ssh/id_ed25519.pub" || true)
            [[ -n "$(app_webhook_url "$app")" && -n "$(app_get "$app" webhook_token)" ]] || skip="skip_webhook"
            if [[ "$(app_get "$app" git_public)" == "true" ]]; then
                # Nothing to offer a token for: it is read over https, by anybody.
                git_verify_repo_access "$app" "$cur_repo" "${cur_branch:-main}" || true
            else
                git_verify_repo_access "$app" "$cur_repo" "${cur_branch:-main}" "$(app_get "$app" domain)" \
                    "$(app_get "$app" webhook_token)" "$pk" "$skip" || true
                [[ -n "${GIT_PROVIDER:-}" ]] && git_save_app_data "$app" "$GIT_PROVIDER" "${GIT_DEPLOY_KEY_ID:-}" "${GIT_WEBHOOK_ID:-}"
            fi
        fi
    fi
    if [[ -n "${ARG_node_build+x}" || "${ARG_no_node_build:-}" == "true" ]]; then
        if [[ "${ARG_no_node_build:-}" == "true" || -z "${ARG_node_build:-}" ]]; then
            app_unset "$app" node_build
            _sync_node_build_script "$app"
            success "Node build disabled"; changed=true
        else
            _validate_node_build_cmd "${ARG_node_build}" || {
                error "Invalid --node-build. Use npm/npx/yarn/pnpm/bun/node and safe characters only."
                exit 1
            }
            app_set "$app" node_build "${ARG_node_build}"
            _sync_node_build_script "$app"
            _create_deployer_config_for_app "$app"
            success "Node build → ${ARG_node_build}"; changed=true
        fi
    fi
    # Node app options (lib/node.sh). They take effect on the next deploy; the
    # nginx vhost, the recipe and the blue/green state are rewritten now.
    # Laravel (and custom) apps: pin a Node major for asset builds, cipi app run
    # and cipi.yml deploy.post, or follow the server default again.
    if [[ -n "${ARG_node_version:-}" && "$(app_get "$app" runtime)" != "node" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/node.sh"
        if [[ "${ARG_node_version}" == "default" ]]; then
            app_unset "$app" node_version
            success "Node → server default ($(d=$(node_default_major); [[ -n "$d" ]] && echo "Node ${d}" || echo "system Node"))"
        else
            _node_valid_major "${ARG_node_version}" || { error "--node-version must be an even (LTS) major such as 22 or 24, or default"; exit 1; }
            node_is_installed "${ARG_node_version}" || _node_install_major "${ARG_node_version}" || exit 1
            app_set "$app" node_version "${ARG_node_version}"
            success "Node → ${ARG_node_version} (pinned for this app)"
        fi
        _sync_node_build_script "$app"
        _node_recipe_config_write "$app"
        unset ARG_node_version
        changed=true
    fi

    # Laravel Rust: the queue worker, the scheduler and — when Cargo.toml has
    # more than one — the binary to serve with (lib/rust.sh). Laravel Go: the
    # same worker, scheduler and SSR (lib/go.sh); its binary is the main
    # package of the repository, and takes no name.
    if [[ -n "${ARG_queue+x}${ARG_scheduler+x}${ARG_rust_bin+x}${ARG_ssr+x}${ARG_go_main+x}" ]]; then
        local bk; bk=$(app_binary_kind "$app")
        [[ -n "$bk" ]] \
            || { error "--queue, --scheduler and --ssr are for Laravel Rust and Laravel Go apps (--rust-bin for Laravel Rust, --go-main for Laravel Go)"; exit 1; }
        [[ -z "${ARG_rust_bin+x}" || "$bk" == "rust" ]] \
            || { error "--rust-bin is for Laravel Rust apps: '${app}' is a $(binary_label "$bk") app, and its binary is a main package of the repository (--go-main)"; exit 1; }
        [[ -z "${ARG_go_main+x}" || "$bk" == "go" ]] \
            || { error "--go-main is for Laravel Go apps: '${app}' is a $(binary_label "$bk") app, and its binary is a target of Cargo.toml (--rust-bin)"; exit 1; }
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/node.sh"; source "${CIPI_LIB}/${bk}.sh"
        # The frontend build that also writes the SSR bundle, by kind.
        local rv ssr_build=""
        case "$bk" in
            rust) ssr_build="$RUST_SSR_BUILD" ;;
            go)   ssr_build="$GO_SSR_BUILD" ;;
        esac
        if [[ -n "${ARG_queue+x}" ]]; then
            rv=$("${bk}_bool" "${ARG_queue}") || { error "--queue=on or --queue=off"; exit 1; }
            app_set_json "$app" "${bk}_queue" "$rv"
            success "Queue worker → $([[ "$rv" == true ]] && echo "on (queue:work)" || echo off)"
        fi
        if [[ -n "${ARG_scheduler+x}" ]]; then
            rv=$("${bk}_bool" "${ARG_scheduler}") || { error "--scheduler=on or --scheduler=off"; exit 1; }
            app_set_json "$app" "${bk}_scheduler" "$rv"
            case "$bk" in
                rust) rust_crontab_write "$app" "$(app_get "$app" php)" ;;
                go)   go_crontab_write "$app" "$(app_get "$app" php)" ;;
            esac
            success "Scheduler → $([[ "$rv" == true ]] && echo "on (schedule:run every minute)" || echo off)"
        fi
        if [[ -n "${ARG_ssr+x}" ]]; then
            rv=$("${bk}_bool" "${ARG_ssr}") || { error "--ssr=on or --ssr=off"; exit 1; }
            local ssr_port=""
            if [[ "$rv" == true && "$bk" == "rust" ]]; then
                # Laravel Rust has no setting for the address of its SSR
                # server: one app of the server can have it.
                local ssr_holder; ssr_holder=$(rust_ssr_holder "$app")
                [[ -z "$ssr_holder" ]] || { error "$(rust_ssr_taken_msg "$ssr_holder")"; exit 1; }
            elif [[ "$rv" == true ]]; then
                # Laravel Go: a port of the app's own, and its address in .env.
                ssr_port=$(go_ssr_port_ensure "$app") || { error "No free port for Inertia SSR in ${GO_SSR_PORT_MIN}–${GO_SSR_PORT_MAX}"; exit 1; }
            fi
            app_set_json "$app" "${bk}_ssr" "$rv"
            if [[ -f "/home/${app}/shared/.env" ]]; then
                _env_set_or_add "/home/${app}/shared/.env" INERTIA_SSR "$rv"
                [[ -n "$ssr_port" ]] && _env_set_or_add "/home/${app}/shared/.env" INERTIA_SSR_URL "$(go_ssr_url "$ssr_port")"
            fi
            # The default frontend build follows: the one that writes
            # bootstrap/ssr/ with it on, the plain one with it off. A build
            # command of the operator's own is left as it is.
            local nb; nb=$(app_get "$app" node_build)
            if [[ "$rv" == true && "$nb" == "npm run build" ]]; then
                app_set "$app" node_build "$ssr_build"; _sync_node_build_script "$app"
            elif [[ "$rv" == false && "$nb" == "$ssr_build" ]]; then
                app_set "$app" node_build "npm run build"; _sync_node_build_script "$app"
            elif [[ "$rv" == true && "$nb" != "$ssr_build" ]]; then
                warn "The frontend build is '${nb}': it has to write bootstrap/ssr/app.js (${ssr_build})"
            fi
            success "Inertia SSR → $([[ "$rv" == true ]] && echo "on (node bootstrap/ssr/app.js, INERTIA_SSR=true$([[ -n "$ssr_port" ]] && echo ", INERTIA_SSR_URL=$(go_ssr_url "$ssr_port")"))" || echo off)"
        fi
        if [[ -n "${ARG_go_main+x}" ]]; then
            if [[ -z "${ARG_go_main}" || "${ARG_go_main}" == "true" || "${ARG_go_main}" == "." ]]; then
                app_unset "$app" go_main
                success "Main package → . (the repository root)"
            else
                go_main_valid "${ARG_go_main}" || { error "--go-main is a directory of the repository, as go build takes it: ./cmd/server"; exit 1; }
                app_set "$app" go_main "${ARG_go_main}"
                success "Main package → ${ARG_go_main}"
            fi
        fi
        if [[ -n "${ARG_rust_bin+x}" ]]; then
            if [[ -z "${ARG_rust_bin}" || "${ARG_rust_bin}" == "true" || "${ARG_rust_bin}" == "auto" ]]; then
                app_unset "$app" rust_bin
                success "Binary → found from Cargo.toml"
            else
                [[ "${ARG_rust_bin}" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}$ ]] \
                    || { error "Invalid --rust-bin: the name of a [[bin]] target of Cargo.toml"; exit 1; }
                app_set "$app" rust_bin "${ARG_rust_bin}"
                success "Binary → ${ARG_rust_bin}"
            fi
        fi
        _node_state_write "$app"
        _create_deployer_config_for_app "$app"
        [[ -n "${ARG_queue+x}" ]] && info "The worker follows on the next deploy, or now: cipi node restart ${app}"
        [[ -n "${ARG_rust_bin+x}${ARG_ssr+x}${ARG_go_main+x}" ]] && info "Takes effect on the next deploy: cipi deploy ${app}"
        changed=true
    fi

    # --switch: how a deploy of an app with a server of its own (Node SSR,
    # Laravel Rust, Laravel Go) moves to the new release — blue/green, the
    # new one started beside the one serving; or recreate, the one serving
    # stopped first, for an app that cannot run twice (lib/cipi-node-switch.sh).
    if [[ -n "${ARG_switch+x}" ]]; then
        local sw; sw=$(_app_switch_normalize "${ARG_switch}") || {
            error "--switch must be bluegreen (the new release starts beside the one serving) or recreate (the one serving stops first)"; exit 1; }
        if [[ "$(app_get "$app" runtime)" != "node" || "$(app_get "$app" node_mode)" != "ssr" ]]; then
            error "--switch is for apps that run a server of their own: Node SSR, Laravel Rust, Laravel Go"; exit 1
        fi
        if [[ "$sw" == "recreate" ]]; then app_set "$app" node_switch recreate; else app_unset "$app" node_switch; fi
        declare -f _node_state_write >/dev/null 2>&1 || source "${CIPI_LIB}/node.sh"
        _node_state_write "$app"
        if [[ "$sw" == "recreate" ]]; then
            success "Switch → recreate: at each deploy the serving release stops, then the new one starts (nginx answers 502 meanwhile)"
        else
            success "Switch → blue/green: the new release starts beside the one serving, and takes over once it answers"
        fi
        changed=true
    fi

    # --shared-dirs of an app with PHP's recipes — Laravel, Octane, Symfony,
    # WordPress, Laravel Rust, Laravel Go (lib/common.sh). A Node app's are
    # its own, read with its other settings below.
    local sh_kind; sh_kind=$(shared_kind_of_app "$app")
    if [[ -n "${ARG_shared_dirs+x}" && "$sh_kind" != "node" ]]; then
        [[ "${ARG_shared_dirs}" != "true" ]] || { error "--shared-dirs needs a value: --shared-dirs=public/uploads (none: only what the type shares)"; exit 1; }
        local sh_doc sh_old sh_new sh_d
        sh_doc=$(app_get "$app" docroot)
        sh_old=$(app_get "$app" shared_dirs)
        sh_new=$(shared_dirs_clean "$sh_kind" "${ARG_shared_dirs}" "$sh_doc") || exit 1
        if [[ -n "$sh_new" ]]; then app_set "$app" shared_dirs "$sh_new"; else app_unset "$app" shared_dirs; fi
        _deployer_shared_hook "$app"
        success "Shared directories → $(printf '%s\n' $(shared_default_dirs "$sh_kind" "$sh_doc") ${sh_new//,/ } | paste -sd, - | sed 's/,/, /g')"
        while IFS= read -r sh_d; do
            [[ -z "$sh_d" || ",${sh_new}," == *",${sh_d},"* ]] \
                || info "${sh_d} is no longer shared: its files stay in /home/${app}/shared/${sh_d}, new releases do not link them"
        done <<< "${sh_old//,/$'\n'}"
        info "Takes effect on the next deploy: cipi deploy ${app}"
        changed=true
        unset ARG_shared_dirs
    fi

    if [[ -n "${ARG_build:-}${ARG_start:-}${ARG_output:-}${ARG_health_path:-}${ARG_node_version:-}${ARG_shared_dirs+x}" \
          || ( -n "${ARG_node:-}" && "${ARG_node}" != "true" ) ]]; then
        [[ "$(app_get "$app" runtime)" == "node" ]] || { error "--build/--start/--output/--health-path/--node-version/--shared-dirs/--node are for Node apps"; exit 1; }
        if [[ -n "${ARG_shared_dirs+x}" && -n "$(app_binary_kind "$app")" ]]; then
            error "--shared-dirs is not for $(binary_label "$(app_binary_kind "$app")") apps: storage/ is shared already"; exit 1
        fi
        if [[ "$(app_get "$app" node_framework)" == "laravel-rust" && ( -n "${ARG_start:-}${ARG_output:-}" || -n "${ARG_node:-}" ) ]]; then
            error "'${app}' is a Laravel Rust app: --node, --start and --output do not apply (it starts the binary Cipi builds)."
            echo "  It takes --build, --health-path, --node-version, --queue, --scheduler and --rust-bin."
            exit 1
        fi
        if [[ "$(app_get "$app" node_framework)" == "laravel-go" && ( -n "${ARG_start:-}${ARG_output:-}" || -n "${ARG_node:-}" ) ]]; then
            error "'${app}' is a Laravel Go app: --node, --start and --output do not apply (it starts the binary Cipi builds)."
            echo "  It takes --build, --health-path, --node-version, --queue, --scheduler, --ssr and --go-main."
            exit 1
        fi
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/node.sh"
        local nmode; nmode=$(app_get "$app" node_mode)
        # Against the mode and the output this command leaves the app with, and
        # before anything is written.
        local nshared nshared_old nshared_out=""
        [[ "${ARG_shared_dirs:-}" != "true" ]] || { error "--shared-dirs needs a value: --shared-dirs=media (none: nothing shared)"; exit 1; }
        nshared_old=$(app_get "$app" node_shared_dirs)
        if [[ "${ARG_node:-$nmode}" != "ssr" ]]; then
            nshared_out="${ARG_output:-$(app_get "$app" node_output)}"; nshared_out="${nshared_out:-dist}"
        fi
        nshared=$(_node_shared_dirs_clean "${ARG_shared_dirs-$nshared_old}" "$nshared_out") || exit 1
        if [[ -n "${ARG_node:-}" && "${ARG_node}" != "$nmode" ]]; then
            _node_valid_mode "${ARG_node}" || { error "--node must be spa, static or ssr"; exit 1; }
            if [[ "${ARG_node}" == "ssr" ]]; then
                local nports; nports=$(_node_allocate_ports) || { error "No two free ports in ${NODE_PORT_MIN}–${NODE_PORT_MAX}"; exit 1; }
                app_set_json "$app" node_ports "$(jq -nc --arg p "$nports" '$p | split(" ") | map(tonumber)')"
                [[ -n "$(app_get "$app" node_start)" ]] || app_set "$app" node_start "npm run start"
                [[ -n "$(app_get "$app" node_health)" ]] || app_set "$app" node_health "/"
            elif [[ "$nmode" == "ssr" ]]; then
                node_app_cleanup "$app"
                app_unset "$app" node_ports
            fi
            [[ "${ARG_node}" != "ssr" && -z "$(app_get "$app" node_output)" ]] && app_set "$app" node_output "dist"
            app_set "$app" node_mode "${ARG_node}"; nmode="${ARG_node}"
            success "Mode → ${ARG_node}"
        fi
        if [[ -n "${ARG_build:-}" ]]; then
            _validate_node_build_cmd "${ARG_build}" || { error "Invalid --build. Use npm/npx/yarn/pnpm/bun/node and safe characters only."; exit 1; }
            app_set "$app" node_build "${ARG_build}"; _sync_node_build_script "$app"; success "Build → ${ARG_build}"
        fi
        if [[ -n "${ARG_start:-}" ]]; then
            _node_valid_start "${ARG_start}" || { error "Invalid --start. A runner (node npm npx pnpm yarn bun) and plain arguments."; exit 1; }
            app_set "$app" node_start "${ARG_start}"; success "Start → ${ARG_start}"
        fi
        if [[ -n "${ARG_output:-}" ]]; then
            _node_valid_output "${ARG_output}" || { error "Invalid --output: a directory inside the repository, e.g. dist"; exit 1; }
            app_set "$app" node_output "${ARG_output}"; success "Output → ${ARG_output}"
        fi
        if [[ -n "${ARG_health_path:-}" ]]; then
            _node_valid_health "${ARG_health_path}" || { error "Invalid --health-path"; exit 1; }
            app_set "$app" node_health "${ARG_health_path}"; success "Health path → ${ARG_health_path}"
        fi
        if [[ -n "${ARG_shared_dirs+x}" ]]; then
            if [[ -n "$nshared" ]]; then app_set "$app" node_shared_dirs "$nshared"; else app_unset "$app" node_shared_dirs; fi
            success "Shared directories → ${nshared:-none}"
            local nsd
            while IFS= read -r nsd; do
                [[ -z "$nsd" || ",${nshared}," == *",${nsd},"* ]] \
                    || info "${nsd} is no longer shared: its files stay in /home/${app}/shared/${nsd}, new releases do not link them"
            done <<< "${nshared_old//,/$'\n'}"
        fi
        if [[ -n "${ARG_node_version:-}" ]]; then
            _node_valid_major "${ARG_node_version}" || { error "--node-version must be an even (LTS) major such as 22 or 24"; exit 1; }
            node_is_installed "${ARG_node_version}" || _node_install_major "${ARG_node_version}" || exit 1
            app_set "$app" node_version "${ARG_node_version}"
            app_sed "$app" "/home/${app}/.bashrc" "s|${NODE_ROOT}/[0-9]*/bin|${NODE_ROOT}/${ARG_node_version}/bin|" 2>/dev/null || true
            success "Node → ${ARG_node_version}"
        fi
        _node_state_write "$app"
        _create_deployer_config_for_app "$app"
        _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
        _nginx_reapply_ssl "$app"
        info "Takes effect on the next deploy: cipi deploy ${app}"
        changed=true
    fi
    if [[ "${ARG_predeploy_snapshot:-}" == "true" ]]; then
        app_set "$app" predeploy_snapshot "true"
        success "Pre-deploy DB snapshot enabled"; changed=true
    elif [[ "${ARG_no_predeploy_snapshot:-}" == "true" ]]; then
        app_unset "$app" predeploy_snapshot
        success "Pre-deploy DB snapshot disabled"; changed=true
    fi
    [[ "$changed" == false ]] && info "Nothing changed. Use --domain, --php, --branch, --env, --repository, --public, --node-build, or --predeploy-snapshot"
    if [[ "$changed" == true ]]; then
        _app_webhook_endpoint_again "$app"
        log_action "APP EDITED: $app $*"

        # Email notification
        local edit_details=""
        [[ -n "${ARG_domain:-}" && -n "$domain_change_from" && "$domain_change_from" != "${ARG_domain}" ]] \
            && edit_details="${edit_details}Domain: ${domain_change_from} → ${ARG_domain}\n"
        [[ -n "${ARG_php:-}" ]] && edit_details="${edit_details}PHP: ${cur_php} → ${ARG_php}\n"
        [[ -n "${ARG_branch:-}" ]] && edit_details="${edit_details}Branch: ${ARG_branch}\n"
        [[ -n "${ARG_repository:-}" ]] && edit_details="${edit_details}Repository: ${ARG_repository}\n"
        [[ -n "${ARG_node_build+x}" || "${ARG_no_node_build:-}" == "true" ]] && edit_details="${edit_details}Node build updated\n"
        [[ "${ARG_predeploy_snapshot:-}" == "true" || "${ARG_no_predeploy_snapshot:-}" == "true" ]] && edit_details="${edit_details}Predeploy snapshot updated\n"
        cipi_notify \
            "Cipi app modified: ${app} on $(hostname)" \
            "An app was modified.\n\nServer: $(hostname)\nApp: ${app}\nDomain: $(app_get "$app" domain)\n\nChanges:\n${edit_details}\nTime: $(notify_now)" \
            app_edit
    fi
}

# The app's webhook on the server's domain, as it should be now: after a
# change of PHP or of runtime (an Octane app has a pool for the receiver
# alone). Nothing without a server domain.
_app_webhook_endpoint_again() {   # <app>
    [[ -n "$(server_domain)" ]] || return 0
    declare -f webhook_endpoint_sync_app >/dev/null 2>&1 || source "${CIPI_LIB}/server-domain.sh"
    webhook_endpoint_sync_app "$1" || true
}

# ── DELETE ────────────────────────────────────────────────────

app_delete() {
    local app="${1:-}"; shift || true
    [[ -z "$app" ]] && { error "Usage: cipi app delete <app> [--force]"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    parse_args "$@"
    # Functions on Lambda answer with this app's code and database: they go
    # first, by their own command (a cut-over app moves its DNS back first).
    if [[ -n "$(vault_read apps.json | jq -r --arg a "$app" '.[$a].serverless.mode // empty' 2>/dev/null)" ]]; then
        error "'${app}' runs on AWS Lambda too — sudo cipi serverless disable ${app} first"
        exit 1
    fi
    local d; d=$(app_get "$app" domain); local p; p=$(app_get "$app" php)

    if [[ "${ARG_force:-}" != "true" ]]; then
        echo ""; warn "Will permanently delete: user, home, database, vhost, workers, SSL"
        confirm "Delete '${app}'?" || { info "Cancelled"; return; }
    fi

    # Git provider cleanup (remove deploy key + webhook from repo)
    local repo; repo=$(app_get "$app" repository)
    if [[ -n "$repo" ]]; then
        source "${CIPI_LIB}/git.sh"
        git_cleanup_repo "$app" "$repo"
    fi

    if [[ "$(app_get "$app" runtime)" == "node" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/node.sh"
        step "Node processes..."; node_app_cleanup "$app"
    fi
    step "Workers...";     supervisorctl stop "${app}-worker-"* 2>/dev/null||true; supervisorctl stop "${app}-octane" 2>/dev/null||true; supervisorctl stop "${app}-reverb" 2>/dev/null||true; supervisorctl stop "${app}-horizon" 2>/dev/null||true; rm -f "/etc/supervisor/conf.d/${app}.conf"; reload_supervisor
    # The vhost first, then the zone of its page cache (cipi cache), then the
    # reload: a zone nothing uses is harmless, a vhost that names a zone that
    # is gone would stop every reload of nginx.
    declare -f cache_remove_app >/dev/null 2>&1 || source "${CIPI_LIB}/cache.sh" 2>/dev/null || true
    step "Nginx...";       rm -f "/etc/nginx/sites-enabled/${app}" "/etc/nginx/sites-available/${app}" "/etc/nginx/cipi-webhooks/${app}.conf"; nginx_octane_upstream_remove "$app"; if [[ -f "${CIPI_LIB}/shield.sh" ]]; then declare -f shield_remove_app >/dev/null 2>&1 || source "${CIPI_LIB}/shield.sh" 2>/dev/null || true; declare -f shield_remove_app >/dev/null 2>&1 && shield_remove_app "$app"; fi; if [[ -f "${CIPI_LIB}/optimizer.sh" ]]; then declare -f optimizer_remove_app >/dev/null 2>&1 || source "${CIPI_LIB}/optimizer.sh" 2>/dev/null || true; declare -f optimizer_remove_app >/dev/null 2>&1 && optimizer_remove_app "$app"; fi; if [[ -f "${CIPI_LIB}/analytics.sh" ]]; then declare -f analytics_remove_app >/dev/null 2>&1 || source "${CIPI_LIB}/analytics.sh" 2>/dev/null || true; declare -f analytics_remove_app >/dev/null 2>&1 && analytics_remove_app "$app"; fi; if [[ -f "${CIPI_LIB}/secscan.sh" ]]; then declare -f secscan_remove_app >/dev/null 2>&1 || source "${CIPI_LIB}/secscan.sh" 2>/dev/null || true; declare -f secscan_remove_app >/dev/null 2>&1 && secscan_remove_app "$app"; fi; if [[ -d "/var/lib/cipi/wp/${app}" && -f "${CIPI_LIB}/wp.sh" ]]; then declare -f wp_remove_app >/dev/null 2>&1 || source "${CIPI_LIB}/wp.sh" 2>/dev/null || true; declare -f wp_remove_app >/dev/null 2>&1 && wp_remove_app "$app"; fi; if [[ -f "${CIPI_CONFIG}/docker.json" && -f "${CIPI_LIB}/docker.sh" ]]; then declare -f docker_unlink_app >/dev/null 2>&1 || source "${CIPI_LIB}/docker.sh" 2>/dev/null || true; declare -f docker_unlink_app >/dev/null 2>&1 && docker_unlink_app "$app"; fi; if [[ -f "${CIPI_CONFIG}/storage.json" && -f "${CIPI_LIB}/storage.sh" ]]; then declare -f storage_remove_app >/dev/null 2>&1 || source "${CIPI_LIB}/storage.sh" 2>/dev/null || true; declare -f storage_remove_app >/dev/null 2>&1 && storage_remove_app "$app"; fi; if [[ -f "${CIPI_CONFIG}/logforward.json" && -f "${CIPI_LIB}/logforward.sh" ]]; then declare -f logforward_refresh >/dev/null 2>&1 || source "${CIPI_LIB}/logforward.sh" 2>/dev/null || true; declare -f logforward_refresh >/dev/null 2>&1 && logforward_refresh; fi; if declare -f cache_remove_app >/dev/null 2>&1; then cache_remove_app "$app"; fi; rm -f "$(_nginx_custom_file "$app")"; reload_nginx
    step "PHP-FPM...";     rm -f "/etc/php/${p}/fpm/pool.d/${app}.conf"; jit_fpm_global_sync "$p" "" "$app" >/dev/null 2>&1 || true; reload_php_fpm "$p" 2>/dev/null||true
    if [[ -n "$(app_get "$app" octane)" ]]; then
        rm -rf "${OCTANE_APP_INI_ROOT:?}/${app}"
        declare -f fphp_app_unset >/dev/null 2>&1 || source "${CIPI_LIB}/frankenphp.sh"
        fphp_app_unset "$app"
    fi
    # Databases linked to the app (cipi db link) are not the app's to take
    # with it: they stay, and the link goes with the app's entry.
    local kept_dbs
    kept_dbs=$(vault_read apps.json | jq -r --arg a "$app" '[(.[$a].databases // [])[] | "\(.name) (\(.engine // "mariadb"))"] | join(", ")' 2>/dev/null || true)
    local skip_db; skip_db=false
    [[ "$(app_get "$app" custom)" == "true" ]] && skip_db=true
    # Made without a database here (lib/app-db.sh): the one with its name on
    # this server, if there is one, is somebody else's.
    if [[ -n "$(app_get "$app" db_at)" ]]; then
        [[ "$(app_get "$app" db_at)" == "external" ]] && info "Its database is not on this server: it stays where it is"
        skip_db=true
    fi
    # The preview of a branch (cipi preview) is temporary, and so is the
    # database made with it — the one that has its name. An app keeps the
    # databases linked to it; a preview takes its own with it.
    if [[ -n "$(app_get "$app" preview_of)" && "$skip_db" == true ]]; then
        local pv_engine
        pv_engine=$(vault_read apps.json | jq -r --arg a "$app" '[(.[$a].databases // [])[] | select(.name == $a)][0].engine // empty' 2>/dev/null || true)
        if [[ -n "$pv_engine" ]]; then
            # shellcheck source=/dev/null
            source "${CIPI_LIB}/db.sh"
            pv_engine=$(db_normalize_engine "$pv_engine" 2>/dev/null || echo "mariadb")
            step "Database of the preview ($(db_engine_label "$pv_engine"))..."
            if db_engine_is_installed "$pv_engine"; then
                db_drop_database "$pv_engine" "$app" "$app" || true
                _db_meta_del "$pv_engine" "$app" 2>/dev/null || true
            fi
            kept_dbs=$(vault_read apps.json | jq -r --arg a "$app" '[(.[$a].databases // [])[] | select(.name != $a) | "\(.name) (\(.engine // "mariadb"))"] | join(", ")' 2>/dev/null || true)
        fi
    fi
    if [[ "$skip_db" != "true" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/db.sh"
        local eng; eng=$(app_get "$app" engine); [[ -z "$eng" ]] && eng="mariadb"
        eng=$(db_normalize_engine "$eng" 2>/dev/null || echo "mariadb")
        step "Database ($(db_engine_label "$eng"))..."
        if db_engine_is_installed "$eng"; then
            db_drop_database "$eng" "$app" "$app" || true
        else
            warn "$(db_engine_label "$eng") not installed — skipping DB drop"
        fi
    fi
    # The app's Meilisearch key outlives the Linux user unless it is revoked
    # here: the engine knows nothing about /etc/cipi/apps.json.
    if [[ -f "${CIPI_CONFIG}/search.json" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/search.sh"
        search_cleanup_app "$app" || true
    fi
    step "Crontab...";     crontab -u "$app" -r 2>/dev/null||true
    step "Sudoers...";     rm -f "/etc/sudoers.d/cipi-${app}" "/etc/sudoers.d/cipi-${app}-yml" "/etc/sudoers.d/cipi-${app}-cache-rules"
    app_logrotate_remove "$app"
    if [[ -f "${CIPI_LIB}/valkey.sh" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/valkey.sh"
        if valkey_has_instance "$app"; then
            step "Valkey instance..."; valkey_instance_remove "$app"
        fi
    fi
    step "Basic auth...";  rm -f "/etc/nginx/cipi-basicauth/${app}.htpasswd"
    step "SSL...";         certbot delete --cert-name "$(domain_cert_name "$d")" --non-interactive 2>/dev/null||true
    # A certificate of the operator's own goes with the app: its key is not left on the server.
    [[ -n "$app" && "$app" != */* && -d "${CIPI_CUSTOM_CERT_DIR}/${app}" ]] && rm -rf "${CIPI_CUSTOM_CERT_DIR:?}/${app}"
    step "User & files..."
    # Encryption at rest (cipi encryption): the app's home is a mount of the
    # volume — it leaves the volume first, and its place is a folder again.
    if [[ -s "${CIPI_CONFIG}/encryption.json" && -f "${CIPI_LIB}/encryption.sh" ]]; then
        source "${CIPI_LIB}/encryption.sh"; encryption_release_app "$app" || true
    fi
    # Kill leftover processes, userdel -r with rm -rf /home/<app> fallback (SSH keys included)
    remove_app_linux_user "$app"
    step "Config...";      app_remove "$app"
    # Sweep leftovers not in apps.json (failed prior deletes / partial userdel)
    purge_orphan_app_users || true
    app_logrotate_sweep || true
    declare -f valkey_instances_sweep >/dev/null && { valkey_instances_sweep || true; }

    log_action "APP DELETED: $app"

    # Email notification
    cipi_notify \
        "Cipi app deleted: ${app} on $(hostname)" \
        "An app was deleted.\n\nServer: $(hostname)\nApp: ${app}\nDomain: ${d}\nPHP: ${p}\nTime: $(notify_now)" \
        app_delete

    echo ""; success "'${app}' deleted"
    [[ -n "$kept_dbs" ]] && echo -e "  ${DIM}Linked database(s) kept: ${kept_dbs} — remove one with: cipi db delete <name>${NC}"
    echo ""
}

# ── ENV / LOGS / TINKER / ARTISAN ─────────────────────────────

# Validate .env key name: [A-Za-z_][A-Za-z0-9_]*
_env_valid_key() {
    [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]
}

# Escape a value for .env (double-quote when needed).
_env_escape_value() {
    local v="$1"
    if [[ "$v" == *" "* || "$v" == *$'\t'* || "$v" == *"#"* || "$v" == *"\""* || "$v" == *"'"* || "$v" == *"\\"* || "$v" == *'$'* || "$v" == *'`'* || "$v" == *"="* ]]; then
        v="${v//\\/\\\\}"
        v="${v//\"/\\\"}"
        printf '"%s"' "$v"
    else
        printf '%s' "$v"
    fi
}

# The functions below work on a path. On an app's .env, as root, each hands
# itself to the app user first (app_of_path and app_call in common.sh): the
# same code, with that user's rights.

# The value of a KEY=value line, from the text after "=", as Laravel reads it:
#   - "in double quotes": what is between them, with \" and \\ taken back;
#   - 'in single quotes': what is between them, as it is;
#   - bare: up to a blank followed by # (a comment), without the blanks
#     around it.
# After a closing quote only blanks and a comment can follow: they are not
# part of the value. Before 5.19.2 a value followed by blanks kept them — and
# its quotes ("x"   was read as "x" with its quotes): the panel showed them,
# then saved them inside new quotes.
_env_value() {   # <text after the "=">
    local raw="$1" t out="" c i n
    t="${raw#"${raw%%[![:space:]]*}"}"
    case "${t:0:1}" in
        '"')
            n=${#t}
            for (( i = 1; i < n; i++ )); do
                c="${t:i:1}"
                if [[ "$c" == '\' ]] && (( i + 1 < n )) && [[ "${t:i+1:1}" == '"' || "${t:i+1:1}" == '\' ]]; then
                    out+="${t:i+1:1}"; i=$(( i + 1 )); continue
                fi
                if [[ "$c" == '"' ]]; then printf '%s' "$out"; return 0; fi
                out+="$c"
            done
            ;;   # never closed: read as a bare value
        "'")
            out="${t:1}"
            if [[ "$out" == *"'"* ]]; then printf '%s' "${out%%"'"*}"; return 0; fi
            ;;
    esac
    raw="${raw%%[[:space:]]#*}"
    raw="${raw#"${raw%%[![:space:]]*}"}"
    raw="${raw%"${raw##*[![:space:]]}"}"
    printf '%s' "$raw"
}

# Read KEY from .env file into stdout (unquoted). Exit 1 if missing.
_env_read_key() {
    local _o; if _o=$(app_of_path "${1:-}"); then _app_own_check "$_o" "$1"; app_call "$_o" "_env_read_key _env_value" _env_read_key "$@" < /dev/null; return; fi
    local file="$1" key="$2" line
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ ^[[:space:]]*# ]] && continue
        [[ -z "${line//[[:space:]]/}" ]] && continue
        if [[ "$line" =~ ^[[:space:]]*export[[:space:]]+ ]]; then
            line="${line#*export }"
            line="${line#"${line%%[![:space:]]*}"}"
        fi
        if [[ "$line" == "${key}="* ]] || [[ "$line" == "${key} ="* ]]; then
            _env_value "${line#*=}"
            return 0
        fi
    done < "$file"
    return 1
}

# Emit all KEY=VALUE pairs as a JSON object on stdout.
_env_to_json() {
    local _o; if _o=$(app_of_path "${1:-}"); then _app_own_check "$_o" "$1"; app_call "$_o" "_env_to_json _env_valid_key _env_value" _env_to_json "$@" < /dev/null; return; fi
    local file="$1"
    local -a args=()
    local line key
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ ^[[:space:]]*# ]] && continue
        [[ -z "${line//[[:space:]]/}" ]] && continue
        if [[ "$line" =~ ^[[:space:]]*export[[:space:]]+ ]]; then
            line="${line#*export }"
            line="${line#"${line%%[![:space:]]*}"}"
        fi
        [[ "$line" == *=* ]] || continue
        key="${line%%=*}"
        key="${key%"${key##*[![:space:]]}"}"
        key="${key#"${key%%[![:space:]]*}"}"
        _env_valid_key "$key" || continue
        args+=(--arg "$key" "$(_env_value "${line#*=}")")
    done < "$file"
    if [[ ${#args[@]} -eq 0 ]]; then
        echo '{}'
    else
        jq -n "${args[@]}" '$ARGS.named'
    fi
}

# Set KEY=VALUE in .env (update in place or append). Preserves comments/other lines.
_env_set_key() {
    local _o; if _o=$(app_of_path "${1:-}"); then _app_own_check "$_o" "$1"; app_call "$_o" "_env_set_key _env_escape_value" _env_set_key "$@" < /dev/null; return; fi
    local file="$1" key="$2" value="$3"
    local escaped tmp found=0 line
    escaped=$(_env_escape_value "$value")
    tmp=$(mktemp)
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == "${key}="* ]] || [[ "$line" == "${key} ="* ]] || [[ "$line" == "export ${key}="* ]]; then
            if [[ "$line" == export* ]]; then
                echo "export ${key}=${escaped}" >> "$tmp"
            else
                echo "${key}=${escaped}" >> "$tmp"
            fi
            found=1
        else
            printf '%s\n' "$line" >> "$tmp"
        fi
    done < "$file"
    if [[ $found -eq 0 ]]; then
        echo "${key}=${escaped}" >> "$tmp"
    fi
    cat "$tmp" > "$file"
    rm -f "$tmp"
}

# Remove KEY from .env.
_env_unset_key() {
    local _o; if _o=$(app_of_path "${1:-}"); then _app_own_check "$_o" "$1"; app_call "$_o" "_env_unset_key" _env_unset_key "$@" < /dev/null; return; fi
    local file="$1" key="$2"
    local tmp line
    tmp=$(mktemp)
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == "${key}="* ]] || [[ "$line" == "${key} ="* ]] || [[ "$line" == "export ${key}="* ]]; then
            continue
        fi
        printf '%s\n' "$line" >> "$tmp"
    done < "$file"
    cat "$tmp" > "$file"
    rm -f "$tmp"
}

# The key of a KEY=value line (export allowed), "-" for a blank line, "#" for
# anything else (a comment, a line that is not a variable).
_env_line_key() {
    local line="$1" key
    [[ -z "${line//[[:space:]]/}" ]] && { echo "-"; return 0; }
    [[ "$line" =~ ^[[:space:]]*# ]] && { echo "#"; return 0; }
    if [[ "$line" =~ ^[[:space:]]*export[[:space:]]+ ]]; then
        line="${line#*export }"
        line="${line#"${line%%[![:space:]]*}"}"
    fi
    [[ "$line" == *=* ]] || { echo "#"; return 0; }
    key="${line%%=*}"
    key="${key%"${key##*[![:space:]]}"}"
    key="${key#"${key%%[![:space:]]*}"}"
    if _env_valid_key "$key"; then echo "$key"; else echo "#"; fi
}

# Put the keys of .env in the order given — `cipi app env <app> --order=…`,
# the panel's drag and drop. The list names every key of the file once.
#   - A key moves with its own line(s), untouched (value, quotes, export), and
#     the comments right above it.
#   - A blank line that started a group stays in front of the key that
#     started it; comments after a key and before a blank line stay with that
#     key; comments between two blank lines go with the key below them.
#   - What comes before the first key (a header) stays first, what comes
#     after the last key stays last.
# 1 with the reason on stderr, and the file as it was.
_env_reorder() {
    local _o; if _o=$(app_of_path "${1:-}"); then _app_own_check "$_o" "$1"; app_call "$_o" "_env_reorder _env_line_key _env_valid_key" _env_reorder "$@" < /dev/null; return; fi
    local file="$1" order="$2"
    local -a L=() T=() want=() keys=()
    local line i j k s n first=-1 last=-1 prev="" prev_end gap_blank tail_done
    while IFS= read -r line || [[ -n "$line" ]]; do
        L+=("$line"); T+=("$(_env_line_key "$line")")
    done < "$file"
    n=${#L[@]}
    for (( i = 0; i < n; i++ )); do
        [[ "${T[i]}" == "-" || "${T[i]}" == "#" ]] && continue
        (( first < 0 )) && first=$i
        last=$i
    done
    (( first >= 0 )) || { echo "the file has no variables" >&2; return 1; }

    # The order: valid keys, each once, exactly the keys of the file.
    IFS=',' read -ra want <<< "$order"
    local -A in_order=() in_file=()
    for k in "${want[@]}"; do
        k="${k//[[:space:]]/}"
        [[ -n "$k" ]] || continue
        _env_valid_key "$k" || { echo "invalid key in the order: ${k}" >&2; return 1; }
        [[ -z "${in_order[$k]:-}" ]] || { echo "${k} is twice in the order" >&2; return 1; }
        in_order[$k]=1; keys+=("$k")
    done
    for (( i = first; i <= last; i++ )); do
        [[ "${T[i]}" == "-" || "${T[i]}" == "#" ]] || in_file[${T[i]}]=1
    done
    for k in "${!in_file[@]}"; do [[ -n "${in_order[$k]:-}" ]] || { echo "the order leaves out ${k}" >&2; return 1; }; done
    for k in "${keys[@]}"; do [[ -n "${in_file[$k]:-}" ]] || { echo "${k} is not in the file" >&2; return 1; }; done

    # The blocks, in the order of the file.
    local -A text=() blank=()
    s=$first
    while (( s > 0 )) && [[ "${T[s-1]}" == "#" ]]; do (( s-- )); done
    local header_end=$s
    prev_end=$s
    for (( i = first; i <= last; i++ )); do
        k="${T[i]}"
        [[ "$k" == "-" || "$k" == "#" ]] && continue
        s=$i
        while (( s > prev_end )) && [[ "${T[s-1]}" == "#" ]]; do (( s-- )); done
        # Between the previous key and this block: comments that follow the
        # previous key go with it; after the first blank line, with this one.
        gap_blank=false; tail_done=false
        local before=""
        for (( j = prev_end; j < s; j++ )); do
            if [[ "${T[j]}" == "-" ]]; then gap_blank=true; tail_done=true; continue; fi
            if [[ "$tail_done" == false && -n "$prev" ]]; then
                text[$prev]+="${L[j]}"$'\n'
            else
                before+="${L[j]}"$'\n'
            fi
        done
        if [[ -n "${text[$k]+x}" ]]; then
            text[$k]+="${before}"
        else
            text[$k]="${before}"; blank[$k]=$gap_blank
        fi
        for (( j = s; j <= i; j++ )); do text[$k]+="${L[j]}"$'\n'; done
        prev="$k"; prev_end=$(( i + 1 ))
    done

    local out
    out=$(mktemp) || return 1
    {
        for (( i = 0; i < header_end; i++ )); do printf '%s\n' "${L[i]}"; done
        local idx=0
        for k in "${keys[@]}"; do
            (( idx > 0 )) && [[ "${blank[$k]}" == true ]] && printf '\n'
            printf '%s' "${text[$k]}"
            (( idx++ )) || true
        done
        for (( i = last + 1; i < n; i++ )); do printf '%s\n' "${L[i]}"; done
    } > "$out" || { rm -f "$out"; return 1; }
    cat "$out" > "$file"
    rm -f "$out"
}

# The whole .env from standard input, written as it is — `cipi app env <app>
# --stdin`, the panel's text editor: no line is parsed, quoted, trimmed or
# moved; comments, blank lines and spaces stay where they were typed. Refused,
# with the file as it was: nothing on standard input, more than 64 KB, a NUL
# byte. Written by the app user, in place (app_write): 640, the same inode.
_app_env_write_raw() {   # <app> <file>
    local app="$1" file="$2" max=65536 buf size rc=0
    buf=$(mktemp) || return 1
    [[ -t 0 ]] && echo "Paste the whole .env, then press Ctrl-D:" >&2
    if ! head -c $(( max + 1 )) > "$buf"; then
        rm -f "$buf"; error "Could not read standard input: the .env is left as it was"; return 1
    fi
    size=$(( $(wc -c < "$buf") ))
    if (( size == 0 )); then
        rm -f "$buf"; error "Nothing on standard input: the .env is left as it was"; return 1
    fi
    if (( size > max )); then
        rm -f "$buf"; error "The text is too long (64 KB at most): the .env is left as it was"; return 1
    fi
    if (( $(tr -d '\000' < "$buf" | wc -c) != size )); then
        rm -f "$buf"; error "The text holds a NUL byte: the .env is left as it was"; return 1
    fi
    app_write "$app" "$file" 640 < "$buf" || rc=$?
    rm -f "$buf"
    (( rc == 0 )) || error "Could not write ${file}"
    return $rc
}

# The .env may name another database now: SQLite, or one elsewhere (lib/app-db.sh).
_app_env_db_mark() {   # <app>
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/app-db.sh" && app_db_mark "$1" || true
}

# What the new .env does not reach by itself, on an app PHP answers for at
# every request: its cached pages were made with the old values, and visitors
# get them until they expire (#683). Said, not done: who changes three keys one
# at a time would empty the cache three times. On Radicle, Acorn has its
# configuration cached by the deploy.
_app_env_stale_note() {   # <app>
    local app="$1" fw doc on
    fw=$(app_framework "$app")
    on=$(vault_read apps.json 2>/dev/null | jq -r --arg a "$app" '.[$a].page_cache.enabled // false' 2>/dev/null) || on=false
    if [[ "$on" == "true" ]]; then
        echo -e "  ${DIM}The cached pages were made with the old values. Empty them: ${NC}${CYAN}sudo cipi cache ${app} clear${NC}"
    fi
    [[ "$fw" == "wordpress" ]] || return 0
    doc=$(app_get "$app" docroot)
    # shellcheck source=/dev/null
    declare -f fw_wp_layout >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
    if [[ "$(fw_wp_layout "$doc")" == "radicle" ]]; then
        echo -e "  ${DIM}Acorn keeps its configuration from the deploy. Read it again: ${NC}${CYAN}sudo cipi app run ${app} wp acorn config:cache${NC}"
    fi
    return 0
}

app_env() {
    local app="${1:-}"; shift || true
    [[ -z "$app" ]] && { error "Usage: cipi app env <app> [--show|--get=KEY|--set=K=V|--unset=KEY|--order=K1,K2,…|--raw|--stdin] [--json]"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    local is_custom; is_custom=$(app_get "$app" custom)
    # A Node, WordPress or Symfony app has one (shared/.env); a custom app has none.
    [[ "$is_custom" == "true" && "$(app_get "$app" runtime)" != "node" && -z "$(app_framework "$app")" ]] && { error "Custom apps have no .env"; exit 1; }

    local env_file="/home/${app}/shared/.env"
    [[ -f "$env_file" ]] || { error ".env not found at ${env_file}"; exit 1; }

    local want_show=false want_json=false want_raw=false want_stdin=false get_key="" order=""
    local -a sets=() unsets=()
    local arg

    for arg in "$@"; do
        case "$arg" in
            --show)  want_show=true ;;
            --raw)   want_raw=true ;;
            --stdin) want_stdin=true ;;
            --json)  want_json=true ;;
            --get=*) get_key="${arg#--get=}" ;;
            --set=*) sets+=("${arg#--set=}") ;;
            --unset=*) unsets+=("${arg#--unset=}") ;;
            --order=*) order="${arg#--order=}"; [[ -n "$order" ]] || { error "--order needs the keys, comma-separated"; exit 1; } ;;
            --*=*|--*)
                error "Unknown flag: ${arg}"
                echo "Use: cipi app env <app> [--show|--get=KEY|--set=K=V|--unset=KEY|--order=K1,K2,…|--raw|--stdin] [--json]"
                exit 1
                ;;
            *)
                error "Unexpected argument: ${arg}"
                exit 1
                ;;
        esac
    done

    # The file as it is — every line, comment, blank line and space: --raw
    # shows it, --stdin replaces it with standard input (the panel's text
    # editor). Nothing is parsed, quoted, trimmed or moved, either way.
    if [[ "$want_raw" == "true" || "$want_stdin" == "true" ]]; then
        if [[ "$want_show" == "true" || -n "$get_key" || -n "$order" || ${#sets[@]} -gt 0 || ${#unsets[@]} -gt 0 ]]; then
            error "--raw and --stdin work on the whole file: not with --show, --get, --set, --unset or --order"
            exit 1
        fi
        if [[ "$want_stdin" == "true" ]]; then
            _app_env_write_raw "$app" "$env_file" || exit 1
            _app_env_db_mark "$app"
            log_action "ENV UPDATED: $app (whole file)"
        fi
        if [[ "$want_raw" == "true" || "$want_json" == "true" ]]; then
            # Through a file, not $(…): that would drop the newlines at the end.
            local out
            out=$(mktemp) || exit 1
            if ! app_read "$app" "$env_file" > "$out"; then
                rm -f "$out"; error "Could not read ${env_file}"; exit 1
            fi
            if [[ "$want_json" == "true" ]]; then
                jq -Rs --arg app "$app" '{app: $app, text: .}' < "$out"
            else
                cat "$out"
            fi
            rm -f "$out"
        else
            success ".env updated"
            _app_env_stale_note "$app"
        fi
        return 0
    fi

    local noninteractive=false
    [[ "$want_show" == "true" || -n "$get_key" || -n "$order" || ${#sets[@]} -gt 0 || ${#unsets[@]} -gt 0 ]] && noninteractive=true

    # The .env is the app user's file: the editor, the edits and the reads
    # below run as that user (app_as in common.sh). As root they followed
    # whatever shared/.env was — a symlink showed any file to the panel
    # (--show, --json) and, after a --set, chown gave it to the app.
    if [[ "$noninteractive" != "true" ]]; then
        _app_own_check "$app" "$env_file"
        cipi_editor_pick
        app_as "$app" "${CIPI_EDITOR[@]}" "$env_file" || { error "${CIPI_EDITOR[0]} exited with an error"; exit 1; }
        app_as "$app" chmod 640 "$env_file" < /dev/null
        _app_env_db_mark "$app"
        success ".env updated"
        _app_env_stale_note "$app"
        return 0
    fi

    # Mutations first
    local pair key value
    for pair in "${sets[@]+"${sets[@]}"}"; do
        [[ "$pair" == *=* ]] || { error "Invalid --set (expected KEY=VALUE): ${pair}"; exit 1; }
        key="${pair%%=*}"
        value="${pair#*=}"
        _env_valid_key "$key" || { error "Invalid env key: ${key}"; exit 1; }
        _env_set_key "$env_file" "$key" "$value"
    done
    for key in "${unsets[@]+"${unsets[@]}"}"; do
        _env_valid_key "$key" || { error "Invalid env key: ${key}"; exit 1; }
        _env_unset_key "$env_file" "$key"
    done
    # The order last: it names the keys the file has once --set/--unset are done.
    if [[ -n "$order" ]]; then
        local why
        if ! why=$(_env_reorder "$env_file" "$order" 2>&1); then
            error "Order not applied: ${why:-could not rewrite .env}"
            exit 1
        fi
    fi
    if [[ ${#sets[@]} -gt 0 || ${#unsets[@]} -gt 0 || -n "$order" ]]; then
        app_as "$app" chmod 640 "$env_file" < /dev/null
        _app_env_db_mark "$app"
        log_action "ENV UPDATED: $app${order:+ (order)}"
    fi

    if [[ -n "$get_key" ]]; then
        _env_valid_key "$get_key" || { error "Invalid env key: ${get_key}"; exit 1; }
        local val
        if ! val=$(_env_read_key "$env_file" "$get_key"); then
            error "Key not found: ${get_key}"
            exit 1
        fi
        if [[ "$want_json" == "true" ]]; then
            jq -n --arg k "$get_key" --arg v "$val" '{($k): $v}'
        else
            printf '%s\n' "$val"
        fi
        return 0
    fi

    # --show, or --json after mutations (API), or human success after set/unset
    if [[ "$want_json" == "true" ]]; then
        _env_to_json "$env_file"
        return 0
    fi

    if [[ "$want_show" == "true" ]]; then
        local line
        while IFS= read -r line || [[ -n "$line" ]]; do
            [[ "$line" =~ ^[[:space:]]*# ]] && continue
            [[ -z "${line//[[:space:]]/}" ]] && continue
            printf '%s\n' "$line"
        done < <(app_read "$app" "$env_file")
        return 0
    fi

    # set/unset without --json/--show
    success ".env updated"
    _app_env_stale_note "$app"
}

# ── The application's own log, by type of app ────────────────
#
# What the app itself writes, beside what the server writes about it (nginx,
# PHP-FPM, the deploys, the workers):
#   laravel        ~/shared/storage/logs/*.log
#   symfony        ~/shared/var/log/*.log                    (prod.log, …)
#   wordpress      wp-content/debug.log of the release being served (Bedrock:
#                  web/app/debug.log, Radicle: public/content/debug.log) —
#                  written with WP_DEBUG_LOG=true — ~/logs/wordpress*.log, for
#                  a WP_DEBUG_LOG that names a file there, and Radicle's
#                  ~/shared/storage/logs/*.log (Acorn); PHP's own errors are
#                  the php type
#   node           ~/logs/node-*.log — the output of the process, both slots
#   laravel-rust   the same (LOG_CHANNEL=stderr), and ~/shared/storage/logs
#   laravel-go     the same two
#   custom         nothing of its own
# --type=app reads it whatever the app is; each kind is also a type by its
# name (laravel, symfony, wordpress, node, rust, go), which is what the panel
# shows — and what an app of another kind is refused with.
_app_log_own_type() {   # <app> → laravel|symfony|wordpress|node|rust|go, or nothing (custom)
    case "$(app_kind "$1")" in
        laravel)      echo laravel ;;
        symfony)      echo symfony ;;
        wordpress)    echo wordpress ;;
        node)         echo node ;;
        laravel-rust) echo rust ;;
        laravel-go)   echo go ;;
    esac
    return 0
}

_app_log_own_patterns() {   # <app> → one glob per line
    local app="$1" home="/home/${1}" docroot
    case "$(app_kind "$app")" in
        laravel)   printf '%s\n' "${home}/shared/storage/logs/*.log" ;;
        symfony)   printf '%s\n' "${home}/shared/var/log/*.log" ;;
        wordpress)
            declare -f fw_wp_content_dir >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
            docroot=$(app_get "$app" docroot)
            printf '%s\n' "${home}/current/$(fw_wp_content_dir "$docroot")/debug.log"
            # Radicle: Acorn's own log, in shared/.
            [[ "$(fw_wp_layout "$docroot")" == "radicle" ]] && printf '%s\n' "${home}/shared/storage/logs/*.log"
            printf '%s\n' "${home}/logs/wordpress*.log" ;;
        node)         printf '%s\n' "${home}/logs/node-*.log" ;;
        laravel-rust) printf '%s\n' "${home}/logs/node-*.log" "${home}/shared/storage/logs/*.log" ;;
        laravel-go)   printf '%s\n' "${home}/logs/node-*.log" "${home}/shared/storage/logs/*.log" ;;
    esac
    return 0
}

# The types an app has, in the order the panel shows them: its own log
# first, then what the server writes. A Node app has no PHP of its own (its
# pool is the webhook receiver's); a custom app has no worker.
app_log_types() {   # <app> → one per line
    local app="$1" own kind
    own=$(_app_log_own_type "$app"); kind=$(app_kind "$app")
    [[ -n "$own" ]] && echo "$own"
    echo nginx
    case "$kind" in node|laravel-rust|laravel-go) ;; *) echo php ;; esac
    case "$kind" in laravel|symfony|laravel-rust|laravel-go) echo worker ;; esac
    [[ "$kind" == "custom" && -z "$(app_get "$app" repository)" ]] || echo deploy
}

# The globs of one type for one app, in APP_LOG_PATTERNS. 1 for a type the
# app has not, with the reason in APP_LOG_ERROR. (Not through $(…): both are
# for the caller.)
_app_log_patterns() {   # <app> <type>
    local app="$1" type="$2" logs="/home/${1}/logs" own p
    APP_LOG_ERROR=""; APP_LOG_PATTERNS=()
    own=$(_app_log_own_type "$app")
    case "$type" in
        nginx)   APP_LOG_PATTERNS=("${logs}/nginx-*.log") ;;
        php)     APP_LOG_PATTERNS=("${logs}/php-fpm-*.log") ;;
        worker)  APP_LOG_PATTERNS=("${logs}/worker-*.log") ;;
        deploy)  APP_LOG_PATTERNS=("${logs}/deploy.log") ;;
        app)
            if [[ -n "$own" ]]; then mapfile -t APP_LOG_PATTERNS < <(_app_log_own_patterns "$app")
            else APP_LOG_PATTERNS=("${logs}/*.log"); fi ;;
        laravel|symfony|wordpress|node|rust|go)
            if [[ "$type" == "$own" ]]; then
                mapfile -t APP_LOG_PATTERNS < <(_app_log_own_patterns "$app")
            elif [[ "$type" == "laravel" && -z "$own" ]]; then
                # A custom app asked for "laravel", as before 5.24.0: what it has.
                APP_LOG_PATTERNS=("${logs}/*.log")
            elif [[ "$type" == "laravel" ]]; then
                # "laravel" was the name of the app's own log before each kind
                # had one: a panel or a script that still asks for it on a
                # Symfony app gets var/log, as it did — never a refusal.
                mapfile -t APP_LOG_PATTERNS < <(_app_log_own_patterns "$app")
            else
                APP_LOG_ERROR="'${app}' is a $(app_kind "$app") app: it has no ${type} log. Its types: all app $(app_log_types "$app" | paste -sd' ' -)"
                return 1
            fi ;;
        all)
            # The app's own log first, then what the server writes about it.
            # What is in ~/logs already (a Node app's process) is not named twice.
            if [[ -n "$own" ]]; then
                while IFS= read -r p; do
                    [[ -n "$p" && "$p" != "${logs}/"* ]] && APP_LOG_PATTERNS+=("$p")
                done < <(_app_log_own_patterns "$app")
            fi
            APP_LOG_PATTERNS+=("${logs}/*.log") ;;
        *)
            APP_LOG_ERROR="Unknown log type: ${type}. Use: all app $(app_log_types "$app" | paste -sd' ' -)"
            return 1 ;;
    esac
    return 0
}

app_logs() {
    local app="${1:-}"; shift||true
    [[ -z "$app" ]] && { error "Usage: cipi app logs <app> [--type=all|app|nginx|php|worker|deploy|laravel|symfony|wordpress|node|rust|go] [--types [--json]]"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    unset ARG_type ARG_types ARG_json
    parse_args "$@"
    # cipi app logs <app> --types: which logs this app has.
    if [[ "${ARG_types:-}" == "true" ]]; then
        if [[ "${ARG_json:-}" == "true" ]]; then
            jq -n --arg app "$app" --arg kind "$(app_kind "$app")" --arg own "$(_app_log_own_type "$app")" \
                --argjson types "$(app_log_types "$app" | jq -R . | jq -sc .)" \
                '{app: $app, kind: $kind, app_log: (if $own == "" then null else $own end), types: $types}'
        else
            app_log_types "$app"
        fi
        return 0
    fi
    _app_log_patterns "$app" "${ARG_type:-all}" || { error "${APP_LOG_ERROR:-Unknown log type}"; exit 1; }
    _app_logs_follow "$app" "${APP_LOG_PATTERNS[@]}"
}

# tail -f on the app's logs, as the app user. ~/logs and storage/logs belong
# to the app: read as root, a symlink there called x.log was a way to read
# any file of the server — on the admin's terminal here, in the panel for
# `cipi app logs read`. The logs root writes (nginx, supervisor, deploy) are
# reached through the symlinks in ~/logs, which the app user can read (5.9.0).
# Returns 1 when no file matches.
_app_logs_follow() {   # <app> <glob>…
    local app="$1"; shift
    (cd / && sudo -u "$app" /bin/bash -c '
        shopt -s nullglob
        files=()
        for p in "$@"; do for f in $p; do [[ -f "$f" && -r "$f" ]] && files+=("$f"); done; done
        (( ${#files[@]} > 0 )) || { echo "No log files yet" >&2; exit 1; }
        exec tail -f -- "${files[@]}"' _ "$@")
}

# Non-following paginated snapshot for the panel API (open_basedir blocks PHP reads under /home).
app_logs_read() {
    local app="${1:-}"; shift||true
    [[ -z "$app" ]] && { error "Usage: cipi app logs read <app> [--type=T] [--page=N] [--per-page=N]"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    unset ARG_types
    parse_args "$@"
    # cipi app logs read <app> --types: the logs this app has, for the panel.
    if [[ "${ARG_types:-}" == "true" ]]; then
        jq -n --arg app "$app" --arg kind "$(app_kind "$app")" --arg own "$(_app_log_own_type "$app")" \
            --argjson types "$(app_log_types "$app" | jq -R . | jq -sc .)" \
            '{app: $app, kind: $kind, app_log: (if $own == "" then null else $own end), types: $types}'
        return 0
    fi
    local type="${ARG_type:-all}"
    local page="${ARG_page:-1}"
    local per_page="${ARG_per_page:-50}"

    if ! [[ "$page" =~ ^[0-9]+$ && "$per_page" =~ ^[0-9]+$ ]]; then
        error "page and per-page must be positive integers"
        exit 1
    fi

    # The same types, and the same files, as `cipi app logs` (_app_log_patterns).
    _app_log_patterns "$app" "$type" || { error "${APP_LOG_ERROR:-Unknown log type: ${type}}"; exit 1; }

    local pattern
    for pattern in "${APP_LOG_PATTERNS[@]}"; do
        _cipi_emit_log_page "$app" "$pattern" "$page" "$per_page"
    done
}

# One page of every file a glob matches, read as the app user (see
# _app_logs_follow). <page> and <per-page> are digits: checked by the caller.
_cipi_emit_log_page() {
    local app="$1" pattern="$2" page="$3" per_page="$4"
    (cd / && sudo -u "$app" /bin/bash -c '
        shopt -s nullglob
        for f in $1; do
            [[ -f "$f" && -r "$f" ]] || continue
            total=$(wc -l < "$f" | tr -d " \n")
            echo "===CIPI_LOG_FILE:${f}:${total}==="
            /usr/bin/tail -n "$(( $2 * $3 ))" "$f" | /usr/bin/head -n "$3"
            echo "===CIPI_LOG_END==="
        done' _ "$pattern" "$page" "$per_page") 2>/dev/null || true
}

app_tinker() {
    local app="${1:-}"; [[ -z "$app" ]] && { error "Usage: cipi app tinker <app>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    local is_custom; is_custom=$(app_get "$app" custom)
    [[ "$is_custom" == "true" ]] && { error "Custom apps have no Artisan"; exit 1; }
    local p; p=$(app_get "$app" php)
    sudo -u "$app" /usr/bin/php"$p" "/home/${app}/current/artisan" tinker
}

app_artisan() {
    local app="${1:-}"; shift||true
    [[ -z "$app" ]] && { error "Usage: cipi app artisan <app> <cmd>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    # Laravel Rust: the commands are compiled into the app's binary, and run
    # from the release being served — that is where it reads .env. Laravel Go
    # the same: one binary, bin/app, with its commands in it.
    if [[ -n "$(app_binary_kind "$app")" ]]; then
        [[ $# -eq 0 ]] && { error "No command  (e.g. cipi app artisan ${app} migrate:status)"; exit 1; }
        [[ -x "/home/${app}/current/bin/app" ]] || { error "'${app}' has no release yet: cipi deploy ${app}"; exit 1; }
        (cd "/home/${app}/current" && sudo -u "$app" "/home/${app}/current/bin/app" "$@")
        return
    fi
    local is_custom; is_custom=$(app_get "$app" custom)
    [[ "$is_custom" == "true" ]] && { error "Custom apps have no Artisan"; exit 1; }
    [[ $# -eq 0 ]] && { error "No artisan command"; exit 1; }
    local p; p=$(app_get "$app" php)
    sudo -u "$app" /usr/bin/php"$p" "/home/${app}/current/artisan" "$@"
}

# Whitelisted binaries for `cipi app run` (panel API / scripts). No shell, no network tools.
# ll → ls -al. Runs as the app user under the app home (current/ or htdocs/ or ~).
# wp is WP-CLI (cipi package install wp-cli), on the app's own PHP; Symfony's
# console is `php bin/console …`, and php is the app's PHP too.
_APP_RUN_COMMANDS=(
    composer npm npx yarn pnpm
    ls ll cat head tail pwd du wc file stat tree
    mkdir touch cp mv ln unlink rm rmdir
    tar unzip zip gzip gunzip
    git php node wp
    which realpath basename dirname find
)

# The commands worth a click for each type of app (app_kind): what the panel
# puts above the input, and `cipi app run --commands <app>` prints. A
# suggestion only fills the input — what runs is checked like any other.
_app_run_suggested() {   # <laravel|wordpress|symfony|laravel-rust|laravel-go|node|custom>
    # Written for where the command runs (app_run): the release being served
    # for everything deployed in releases — no .git there, Deployer archives
    # the code — and htdocs, a git checkout, for a custom app.
    case "${1:-}" in
        wordpress)
            printf '%s\n' \
                'wp core version' 'wp plugin list' 'wp theme list' 'wp cache flush' 'wp rewrite flush' \
                'wp cron event list' 'wp core verify-checksums' 'wp db check' \
                'composer install --no-dev --no-interaction' 'du -sh .' ;;
        symfony)
            printf '%s\n' \
                'php bin/console about' 'php bin/console cache:clear' 'php bin/console cache:warmup' \
                'php bin/console doctrine:migrations:status' 'php bin/console doctrine:migrations:migrate --no-interaction' \
                'php bin/console messenger:stats' 'php bin/console debug:router' \
                'composer install --no-dev --no-interaction' 'npm ci' 'npm run build' 'du -sh .' ;;
        laravel-rust|laravel-go)
            printf '%s\n' \
                'npm ci' 'npm run build' 'ls -al bin' 'du -sh .' ;;
        node)
            printf '%s\n' \
                'npm ci' 'npm run build' 'npm ls --depth=0' 'node --version' 'du -sh .' ;;
        custom)
            printf '%s\n' \
                'ls -al' 'du -sh .' 'git status' 'composer install --no-dev --no-interaction' 'php -v' ;;
        *)
            printf '%s\n' \
                'composer install --no-dev --no-interaction' 'composer dump-autoload --optimize' \
                'npm ci' 'npm run build' 'ls -al' 'du -sh .' ;;
    esac
}

# {app, type, commands, suggested} — for the panel and scripts.
_app_run_commands_for_json() {   # <app>
    local app="$1" kind
    kind=$(app_kind "$app")
    jq -n --arg app "$app" --arg type "$kind" \
        --argjson commands "$(printf '%s\n' "${_APP_RUN_COMMANDS[@]}" | jq -R . | jq -sc .)" \
        --argjson suggested "$(_app_run_suggested "$kind" | jq -R . | jq -sc .)" \
        --argjson wp "$(command -v wp >/dev/null 2>&1 && echo true || echo false)" \
        '{app: $app, type: $type, commands: $commands, suggested: $suggested, wp_cli: $wp}'
}

_app_run_is_allowed() {
    local c="$1" x
    for x in "${_APP_RUN_COMMANDS[@]}"; do
        [[ "$x" == "$c" ]] && return 0
    done
    return 1
}

_app_run_print_commands() {
    local c
    if [[ "${1:-}" == "--json" ]]; then
        printf '['
        local first=1
        for c in "${_APP_RUN_COMMANDS[@]}"; do
            [[ $first -eq 1 ]] && first=0 || printf ','
            jq -n --arg c "$c" '$c' | tr -d '\n'
        done
        printf ']\n'
    else
        echo "Allowed commands for: cipi app run <app> <cmd> [args...]"
        echo "Runs as the app user in current/ (Laravel), htdocs/ (custom), or ~."
        echo ""
        for c in "${_APP_RUN_COMMANDS[@]}"; do
            echo "  ${c}"
        done
        echo ""
        echo "Per app, with what is worth running there: cipi app run --commands <app>"
        echo "Notes: non-interactive only (no nano/vim/less/tinker/ssh/bash)."
        echo "       wp is WP-CLI (cipi package install wp-cli); Symfony's console is: php bin/console …"
        echo "       no shell metacharacters; no path '..'; absolute paths only under /home/<app>."
        echo "       find: -exec/-delete blocked. rm: --no-preserve-root and / blocked. ll = ls -al."
        echo "       git/composer/npm interactive subcommands and tail -f are blocked."
    fi
}

_app_run_validate_arg() {
    local arg="$1" app="$2"
    local home="/home/${app}"
    if [[ "$arg" =~ [\;\|\&\`\$\(\)\<\>$'\n\r'\\] ]]; then
        error "Disallowed characters in argument: ${arg}"
        return 1
    fi
    if [[ "$arg" == *..* ]]; then
        error "Path traversal (..) is not allowed"
        return 1
    fi
    if [[ "$arg" == /* ]]; then
        case "$arg" in
            "${home}"|"${home}"/*) ;;
            *) error "Absolute path outside app home: ${arg}"; return 1 ;;
        esac
    fi
    return 0
}

# Resolve argv for app run after the binary name. Maps ll → ls -al.
# Sets global _APP_RUN_ARGV array.
_app_run_build_argv() {
    local cmd="$1"; shift || true
    _APP_RUN_ARGV=()
    case "$cmd" in
        ll) _APP_RUN_ARGV=(ls -al "$@") ;;
        *)  _APP_RUN_ARGV=("$cmd" "$@") ;;
    esac
}

app_run() {
    # cipi app run --commands [--json]              the whitelist
    # cipi app run --commands <app> [--json]        the whitelist, and what is worth running in this app
    # cipi app run <app> <cmd> [args...]
    if [[ "${1:-}" == "--commands" || "${1:-}" == "commands" || "${2:-}" == "--commands" ]]; then
        local for_app="" a
        for a in "$@"; do
            case "$a" in --app=*) for_app="${a#--app=}" ;; --*|commands) ;; *) [[ -n "$for_app" ]] || for_app="$a" ;; esac
        done
        unset ARG_json
        parse_args "$@"
        if [[ -n "$for_app" ]]; then
            app_exists "$for_app" || { error "App '${for_app}' not found"; exit 1; }
            if [[ "${ARG_json:-}" == "true" ]]; then
                _app_run_commands_for_json "$for_app"
            else
                local kind; kind=$(app_kind "$for_app")
                echo "Suggested for '${for_app}' (${kind}):"
                _app_run_suggested "$kind" | sed "s/^/  cipi app run ${for_app} /"
                echo ""
                _app_run_print_commands
            fi
            return 0
        fi
        if [[ "${ARG_json:-}" == "true" ]]; then
            _app_run_print_commands --json
        else
            _app_run_print_commands
        fi
        return 0
    fi

    local app="${1:-}"; shift || true
    local cmd="${1:-}"; shift || true
    [[ -z "$app" || -z "$cmd" ]] && {
        error "Usage: cipi app run <app> <cmd> [args...]  |  cipi app run --commands [--json]"
        exit 1
    }
    app_exists "$app" || { error "Not found"; exit 1; }

    if ! _app_run_is_allowed "$cmd"; then
        error "Command not allowed: ${cmd}"
        info "List allowed commands: cipi app run --commands"
        exit 1
    fi

    local arg
    for arg in "$@"; do
        _app_run_validate_arg "$arg" "$app" || exit 1
    done

    # Reject interactive / dangerous flags (editors, pagers, REPLs are not in the whitelist)
    case "$cmd" in
        find)
            for arg in "$@"; do
                case "$arg" in
                    -exec|-execdir|-ok|-okdir|-delete)
                        error "find flag not allowed: ${arg}"; exit 1 ;;
                esac
            done
            ;;
        rm)
            for arg in "$@"; do
                case "$arg" in
                    --no-preserve-root|/|/home|/home/)
                        error "rm target not allowed: ${arg}"; exit 1 ;;
                esac
            done
            ;;
        php)
            for arg in "$@"; do
                case "$arg" in
                    -a|--interactive|-S|--server|-r|--run|-t)
                        error "php flag not allowed via app run: ${arg}"; exit 1 ;;
                esac
            done
            ;;
        node)
            for arg in "$@"; do
                case "$arg" in
                    -e|--eval|-p|--print|-i|--interactive|--inspect|--inspect-brk)
                        error "node flag not allowed via app run: ${arg}"; exit 1 ;;
                esac
            done
            ;;
        tail)
            for arg in "$@"; do
                case "$arg" in
                    -f|--follow|--follow=*)
                        error "tail --follow is interactive; use app logs instead"; exit 1 ;;
                esac
            done
            ;;
        git)
            # Block interactive git UIs / patch modes
            local prev=""
            for arg in "$@"; do
                case "$arg" in
                    -i|--interactive|-p|--patch|--edit)
                        error "git interactive flag not allowed: ${arg}"; exit 1 ;;
                esac
                if [[ "$prev" == "rebase" || "$prev" == "add" || "$prev" == "checkout" || "$prev" == "reset" || "$prev" == "stash" || "$prev" == "clean" || "$prev" == "commit" ]]; then
                    case "$arg" in
                        -i|--interactive|-p|--patch|-e|--edit)
                            error "git ${prev} ${arg} is interactive; not allowed"; exit 1 ;;
                    esac
                fi
                prev="$arg"
            done
            ;;
        composer)
            for arg in "$@"; do
                case "$arg" in
                    shell|browse|fund)
                        error "composer ${arg} is interactive; not allowed"; exit 1 ;;
                esac
            done
            ;;
        npm|npx|yarn|pnpm)
            for arg in "$@"; do
                case "$arg" in
                    explore|init|login|adduser|edit)
                        error "${cmd} ${arg} is interactive; not allowed"; exit 1 ;;
                esac
            done
            ;;
        wp)
            # WP-CLI: nothing that opens an editor, a prompt or a REPL.
            command -v wp >/dev/null 2>&1 || {
                error "WP-CLI is not installed on this server"
                info "Install it: cipi package install wp-cli"
                exit 1
            }
            local wprev=""
            for arg in "$@"; do
                case "$arg" in
                    shell|edit|--prompt|--prompt=*)
                        error "wp ${arg} is interactive; not allowed"; exit 1 ;;
                    cli)
                        [[ "$wprev" == "db" ]] && { error "wp db cli is interactive; not allowed"; exit 1; } ;;
                esac
                wprev="$arg"
            done
            ;;
    esac

    local home="/home/${app}"
    local workdir="$home"
    local is_custom; is_custom=$(app_get "$app" custom)
    if [[ "$(app_get "$app" runtime)" == "node" || -n "$(app_framework "$app")" ]]; then
        # Deployed in releases: Node, Laravel Rust and Laravel Go apps, and WordPress and
        # Symfony ones — which ran in ~ until 5.24.0, where `composer install`
        # or `php bin/console` found nothing.
        [[ -d "${home}/current" ]] && workdir="${home}/current"
    elif [[ "$is_custom" == "true" ]]; then
        [[ -d "${home}/htdocs" ]] && workdir="${home}/htdocs"
    else
        [[ -d "${home}/current" ]] && workdir="${home}/current"
    fi

    _app_run_build_argv "$cmd" "$@"
    # php is the app's PHP, as it is in the app's own shell (~/.bashrc) —
    # not whatever `php` is on the server: `php bin/console` of a Symfony app
    # on 8.4 must not run on the server's 8.6.
    if [[ "$cmd" == "php" ]]; then
        local app_php; app_php=$(app_get "$app" php)
        [[ -n "$app_php" && -x "/usr/bin/php${app_php}" ]] && _APP_RUN_ARGV[0]="/usr/bin/php${app_php}"
    fi

    # Force non-interactive environment (no pagers, no prompts).
    # GNU env: options (-C) first, then NAME=VALUE, then COMMAND.
    # Do NOT put `--` after assignments — env would try to exec `--` itself.
    local -a env_vars=(
        CI=true
        DEBIAN_FRONTEND=noninteractive
        GIT_TERMINAL_PROMPT=0
        GIT_PAGER=cat
        PAGER=cat
        COMPOSER_NO_INTERACTION=1
        NPM_CONFIG_YES=true
    )
    # npm/node from the app's Node major, or the server default.
    local node_bin
    declare -f node_bin_for_app >/dev/null 2>&1 || source "${CIPI_LIB}/node.sh"
    node_bin=$(node_bin_for_app "$app")
    [[ -n "$node_bin" ]] && env_vars+=("PATH=${node_bin}:/usr/local/bin:/usr/bin:/bin")

    # Auto --no-interaction for composer when missing
    if [[ "$cmd" == "composer" ]]; then
        local has_ni=0 a
        for a in "${_APP_RUN_ARGV[@]:1}"; do
            [[ "$a" == "--no-interaction" || "$a" == "-n" ]] && has_ni=1
        done
        [[ $has_ni -eq 0 ]] && _APP_RUN_ARGV+=(--no-interaction)
    fi

    # Run without a login shell so aliases/profile cannot inject code.
    sudo -u "$app" -H -- /usr/bin/env -C "$workdir" "${env_vars[@]}" "${_APP_RUN_ARGV[@]}"
}

# ── ALIAS ─────────────────────────────────────────────────────

# Ensure domain is in the app's aliases[]. Returns 0 if newly added, 1 if already present.
_alias_ensure() {
    local app="$1" dom="$2"
    local primary; primary=$(app_get "$app" domain)
    [[ "$dom" == "$primary" ]] && return 1
    if vault_read apps.json | jq -e --arg a "$app" --arg d "$dom" '(.[$a].aliases // []) | index($d) != null' &>/dev/null; then
        return 1
    fi
    domain_is_used_by_other_app "$dom" "$app" && { error "Domain '${dom}' is already used by app '${DOMAIN_USED_BY_APP}'"; exit 1; }
    domain_is_used_by_panel "$dom" && { error "Domain '${dom}' is used by ${DOMAIN_USED_BY_PANEL}: the panel has a domain of its own"; exit 1; }
    validate_domain "$dom" || { error "Invalid domain"; exit 1; }
    vault_read apps.json | jq --arg a "$app" --arg d "$dom" '.[$a].aliases+=[$d]|.[$a].aliases|=unique' | vault_write apps.json
    ensure_apps_json_api_access
    return 0
}

alias_add() {
    local app="${1:-}" dom="${2:-}"
    [[ -z "$app" || -z "$dom" ]] && { error "Usage: cipi alias add <app> <domain>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    validate_domain_or_wildcard "$dom" || { error "Invalid domain"; exit 1; }
    local primary; primary=$(app_get "$app" domain)
    [[ "$dom" == "$primary" ]] && { error "'${dom}' is already the primary domain"; exit 1; }
    domain_is_used_by_other_app "$dom" "$app" && { error "Domain '${dom}' is already used by app '${DOMAIN_USED_BY_APP}'"; exit 1; }
    domain_is_used_by_panel "$dom" && { error "Domain '${dom}' is used by ${DOMAIN_USED_BY_PANEL}: the panel has a domain of its own"; exit 1; }
    if vault_read apps.json | jq -e --arg a "$app" --arg d "$dom" '(.[$a].aliases // []) | index($d) != null' &>/dev/null; then
        info "'${dom}' is already an alias of '${app}'"; return
    fi
    vault_read apps.json | jq --arg a "$app" --arg d "$dom" '.[$a].aliases+=[$d]|.[$a].aliases|=unique' | vault_write apps.json
    ensure_apps_json_api_access
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    _nginx_reapply_ssl "$app"
    log_action "ALIAS ADDED: $dom → $app"
    cipi_notify \
        "Cipi alias added: ${dom} → ${app} on $(hostname)" \
        "A domain alias was added.\n\nServer: $(hostname)\nApp: ${app}\nAlias: ${dom}\nPrimary: $(app_get "$app" domain)\nTime: $(notify_now)" \
        alias_add
    success "'${dom}' added to '${app}'"
    _alias_cert_hint "$app" "$dom"
    nginx_wildcard_guard_note "$app"
}

# What the certificate needs once a name is added: nothing, a reissue, or
# DNS-01 (a wildcard cannot be validated over HTTP-01).
_alias_cert_hint() {
    local app="$1" dom="$2" files
    if files=$(app_tls_files "$app") && cert_file_names "${files%%$'\t'*}" | cert_names_cover "$dom"; then
        info "'${dom}' is already covered by the certificate of '${app}'"
        return 0
    fi
    if app_custom_cert_active "$app"; then
        info "Certificate: the one of your own on '${app}' is not valid for '${dom}' — install one that is: cipi ssl custom ${app} --cert=… --key=…"
    elif [[ "$(app_get "$app" ssl_origin_ca)" == "true" ]]; then
        info "Certificate: cipi zt origin-cert ${app}  (reissues the Origin CA certificate with '${dom}')"
    elif domain_is_wildcard "$dom" && [[ -z "$(app_get "$app" ssl_dns_provider)" ]]; then
        info "Certificate: cipi ssl install ${app} --dns=cloudflare  (a wildcard needs DNS-01 — see: cipi help ssl)"
    else
        info "Certificate: cipi ssl install ${app}  (adds '${dom}' to it)"
    fi
}

alias_remove() {
    local app="${1:-}" dom="${2:-}"
    [[ -z "$app" || -z "$dom" ]] && { error "Usage: cipi alias remove <app> <domain>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }

    local www_mode
    www_mode=$(app_get "$app" www_redirect)
    if [[ "$www_mode" == "to-root" || "$www_mode" == "from-root" ]]; then
        _www_resolve_pair "$(app_get "$app" domain)"
        if [[ "$dom" == "$WWW_PAIR_APEX" || "$dom" == "$WWW_PAIR_HOST" ]]; then
            error "Alias '${dom}' is required by www redirect (${www_mode}). Run: cipi www clear ${app}"
            exit 1
        fi
    fi

    vault_read apps.json | jq --arg a "$app" --arg d "$dom" '.[$a].aliases-=[$d]' | vault_write apps.json
    ensure_apps_json_api_access
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    _nginx_reapply_ssl "$app"
    log_action "ALIAS REMOVED: $dom ← $app"
    cipi_notify \
        "Cipi alias removed: ${dom} from ${app} on $(hostname)" \
        "A domain alias was removed.\n\nServer: $(hostname)\nApp: ${app}\nAlias: ${dom}\nPrimary: $(app_get "$app" domain)\nTime: $(notify_now)" \
        alias_remove
    success "'${dom}' removed from '${app}'"
}

alias_list() {
    local app="${1:-}"; [[ -z "$app" ]] && { error "Usage: cipi alias list <app>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    echo -e "\n${BOLD}Domains for '${app}'${NC}"
    echo -e "  Primary: ${CYAN}$(app_get "$app" domain)${NC}"
    vault_read apps.json | jq -r --arg a "$app" '.[$a].aliases // [] | .[]' | while read -r a; do
        echo -e "  Alias:   ${CYAN}${a}${NC}"
    done
    local www_mode; www_mode=$(app_get "$app" www_redirect)
    case "$www_mode" in
        to-root)   echo -e "  WWW:     ${CYAN}force to-root${NC} (www → apex)" ;;
        from-root) echo -e "  WWW:     ${CYAN}force from-root${NC} (apex → www)" ;;
    esac
    echo ""
}

# ── WWW (canonical www / apex redirects) ──────────────────────
# Sets WWW_PAIR_APEX and WWW_PAIR_HOST from a primary domain.
# A wildcard primary ("*.example.com") takes the pair of its base:
# example.com and www.example.com. Until 5.7.2 it was refused ("no www/apex
# pair"), which left a multi-tenant app with no way to send example.com to
# www.example.com. In nginx the wildcard itself serves www.example.com, and
# the apex joins as an alias (_www_ensure_pair); the dedicated server block
# of the redirect host wins over the wildcard, being an exact name.
_www_resolve_pair() {
    local primary="${1#\*.}"
    if [[ "$primary" == www.* ]]; then
        WWW_PAIR_HOST="$primary"
        WWW_PAIR_APEX="${primary#www.}"
    else
        WWW_PAIR_APEX="$primary"
        WWW_PAIR_HOST="www.${primary}"
    fi
}

# The name of the pair the primary does not serve by itself: the apex for a
# wildcard primary (the wildcard covers www), otherwise the other half.
_www_pair_other() {
    local primary="$1"
    _www_resolve_pair "$primary"
    if domain_is_wildcard "$primary" || [[ "$primary" == "$WWW_PAIR_HOST" ]]; then
        echo "$WWW_PAIR_APEX"
    else
        echo "$WWW_PAIR_HOST"
    fi
}

# Ensure the apex/www counterpart of the primary is present as an alias.
# Returns 0 when it added it (WWW_PAIR_ADDED holds the name), 1 when it was
# already there.
WWW_PAIR_ADDED=""
_www_ensure_pair() {
    local app="$1" primary other
    primary=$(app_get "$app" domain)
    other=$(_www_pair_other "$primary")
    WWW_PAIR_ADDED=""
    if _alias_ensure "$app" "$other"; then
        info "Added alias '${other}'"
        WWW_PAIR_ADDED="$other"
        return 0
    fi
    return 1
}

www_add() {
    local app="${1:-}"
    [[ -z "$app" ]] && { error "Usage: cipi www add <app>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }

    local primary other
    primary=$(app_get "$app" domain)
    other=$(_www_pair_other "$primary")

    if [[ -z "$other" || "$other" == "$primary" ]]; then
        error "Cannot derive www/apex pair from '${primary}'"; exit 1
    fi

    if ! _alias_ensure "$app" "$other"; then
        info "'${other}' is already configured for '${app}'"
        return
    fi

    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    _nginx_reapply_ssl "$app"
    log_action "WWW ADDED: $other → $app"
    cipi_notify \
        "Cipi www alias added: ${other} → ${app} on $(hostname)" \
        "A www/apex alias was added.\n\nServer: $(hostname)\nApp: ${app}\nAlias: ${other}\nPrimary: ${primary}\nTime: $(notify_now)" \
        www_add
    success "'${other}' added to '${app}'"
    _alias_cert_hint "$app" "$other"
}

www_force_to_root() {
    local app="${1:-}"
    [[ -z "$app" ]] && { error "Usage: cipi www force-to-root <app>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }

    _www_ensure_pair "$app" || true
    _www_resolve_pair "$(app_get "$app" domain)"

    app_set "$app" www_redirect "to-root"
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    _nginx_reapply_ssl "$app"
    log_action "WWW FORCE TO-ROOT: $app (${WWW_PAIR_HOST} → ${WWW_PAIR_APEX})"
    cipi_notify \
        "Cipi www force to-root: ${app} on $(hostname)" \
        "WWW canonical redirect enabled (www → apex).\n\nServer: $(hostname)\nApp: ${app}\nRedirect: ${WWW_PAIR_HOST} → ${WWW_PAIR_APEX}\nTime: $(notify_now)" \
        www_force_to_root
    success "WWW redirect: ${WWW_PAIR_HOST} → ${WWW_PAIR_APEX}"
    [[ -n "$WWW_PAIR_ADDED" ]] && _alias_cert_hint "$app" "$WWW_PAIR_ADDED"
    return 0
}

www_force_from_root() {
    local app="${1:-}"
    [[ -z "$app" ]] && { error "Usage: cipi www force-from-root <app>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }

    _www_ensure_pair "$app" || true
    _www_resolve_pair "$(app_get "$app" domain)"

    app_set "$app" www_redirect "from-root"
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    _nginx_reapply_ssl "$app"
    log_action "WWW FORCE FROM-ROOT: $app (${WWW_PAIR_APEX} → ${WWW_PAIR_HOST})"
    cipi_notify \
        "Cipi www force from-root: ${app} on $(hostname)" \
        "WWW canonical redirect enabled (apex → www).\n\nServer: $(hostname)\nApp: ${app}\nRedirect: ${WWW_PAIR_APEX} → ${WWW_PAIR_HOST}\nTime: $(notify_now)" \
        www_force_from_root
    success "WWW redirect: ${WWW_PAIR_APEX} → ${WWW_PAIR_HOST}"
    [[ -n "$WWW_PAIR_ADDED" ]] && _alias_cert_hint "$app" "$WWW_PAIR_ADDED"
    return 0
}

www_clear() {
    local app="${1:-}"
    [[ -z "$app" ]] && { error "Usage: cipi www clear <app>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }

    local mode; mode=$(app_get "$app" www_redirect)
    if [[ "$mode" != "to-root" && "$mode" != "from-root" ]]; then
        info "No www redirect configured for '${app}'"; return
    fi

    app_set "$app" www_redirect ""
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    _nginx_reapply_ssl "$app"
    log_action "WWW CLEAR: $app"
    cipi_notify \
        "Cipi www redirect cleared: ${app} on $(hostname)" \
        "WWW canonical redirect was cleared.\n\nServer: $(hostname)\nApp: ${app}\nTime: $(notify_now)" \
        www_clear
    success "WWW redirect cleared for '${app}'"
}

www_status() {
    local app="${1:-}"
    [[ -z "$app" ]] && { error "Usage: cipi www status <app>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }

    local primary mode
    primary=$(app_get "$app" domain)
    _www_resolve_pair "$primary"
    mode=$(app_get "$app" www_redirect)

    echo -e "\n${BOLD}WWW — ${app}${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    printf "  %-14s ${CYAN}%s${NC}\n" "Primary" "$primary"
    printf "  %-14s ${CYAN}%s${NC}\n" "Apex" "$WWW_PAIR_APEX"
    printf "  %-14s ${CYAN}%s${NC}\n" "WWW" "$WWW_PAIR_HOST"
    case "$mode" in
        to-root)   printf "  %-14s ${GREEN}%s${NC}\n" "Redirect" "to-root (${WWW_PAIR_HOST} → ${WWW_PAIR_APEX})" ;;
        from-root) printf "  %-14s ${GREEN}%s${NC}\n" "Redirect" "from-root (${WWW_PAIR_APEX} → ${WWW_PAIR_HOST})" ;;
        *)         printf "  %-14s ${DIM}%s${NC}\n" "Redirect" "none" ;;
    esac
    echo ""
}

# ── DOMAINS (global mapping) ──────────────────────────────────

# Show every domain and alias across all apps in one table, mapping each name
# to its owning app, kind (primary/alias), app type (Laravel/custom), PHP
# version, web docroot, SSL status (Let's Encrypt live cert for that exact
# name) and the Git repository (or "(SFTP only)" for custom apps with no repo).
domains_list() {
    local _aj; _aj=$(vault_read apps.json)
    if [[ -z "$_aj" || $(echo "$_aj" | jq 'length') -eq 0 ]]; then
        info "No apps. Create one: cipi app create"; return
    fi

    printf "\n${BOLD}%-26s %-10s %-7s %-7s %-4s %-11s %-12s %-12s %-4s %s${NC}\n" \
        "DOMAIN" "APP" "KIND" "TYPE" "PHP" "DOCROOT" "BRANCH" "LAST DEPLOY" "SSL" "REPOSITORY"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    local total=0 secured=0
    # Per row: domain \t app \t kind \t type \t php \t docroot \t branch \t repoflag \t repotext
    # (primary first, then each alias), sorted by domain. Every field is emitted
    # non-empty so `read` (tab is IFS whitespace) cannot collapse blank columns.
    # LAST DEPLOY is derived in bash from the mtime of the app's `current`
    # symlink (Deployer atomically re-points it on every successful deploy).
    while IFS=$'\t' read -r dom app kind type php docroot branch repoflag repotext susp; do
        [[ -z "$dom" ]] && continue
        total=$((total + 1))

        local ssl="${RED}✗${NC}"
        if app_tls_on_disk "$app" "$dom"; then
            ssl="${GREEN}✓${NC}"; secured=$((secured + 1))
        fi

        local deploy="-" cur="/home/${app}/current"
        if [[ -L "$cur" ]]; then
            local ep; ep=$(stat -c %Y "$cur" 2>/dev/null || echo "")
            if [[ -n "$ep" ]]; then
                local now diff; now=$(date +%s); diff=$(( now - ep ))
                (( diff < 0 )) && diff=0
                if   (( diff < 60 ));       then deploy="just now"
                elif (( diff < 3600 ));     then deploy="$(( diff / 60 ))m ago"
                elif (( diff < 86400 ));    then deploy="$(( diff / 3600 ))h ago"
                elif (( diff < 604800 ));   then deploy="$(( diff / 86400 ))d ago"
                elif (( diff < 2592000 ));  then deploy="$(( diff / 604800 ))w ago"
                elif (( diff < 31536000 )); then deploy="$(( diff / 2592000 ))mo ago"
                else                             deploy="$(( diff / 31536000 ))y ago"
                fi
            fi
        fi

        local repo_disp
        if [[ "$repoflag" == "real" ]]; then
            repo_disp="${CYAN}${repotext}${NC}"
        else
            repo_disp="${DIM}${repotext}${NC}"
        fi

        local susp_disp=""
        [[ "$susp" == "true" ]] && susp_disp="  ${YELLOW}⏸ suspended${NC}"

        printf "  %-26s %-10s %-7s %-7s %-4s %-11s %-12s %-12s %b    %b%b\n" \
            "$dom" "$app" "$kind" "$type" "$php" "$docroot" "$branch" "$deploy" "$ssl" "$repo_disp" "$susp_disp"
    done < <(echo "$_aj" | jq -r '
        to_entries[]
        | .key as $app | .value as $v
        | (if $v.framework == "wordpress" then "WP" elif $v.framework == "symfony" then "Symfony"
           elif $v.runtime == "node" then "Node" elif $v.custom == true then "Custom" else "Laravel" end) as $type
        | (if $v.custom == true then ("/" + ($v.docroot // "")) else "public" end) as $docroot
        | (if (($v.branch // "") | length) > 0 then $v.branch else "-" end) as $branch
        | ($v.repository // "") as $repo
        | (if ($repo | length) > 0 then "real" elif $v.custom == true then "sftp" else "none" end) as $repoflag
        | (if ($repo | length) > 0 then $repo elif $v.custom == true then "(SFTP only)" else "-" end) as $repotext
        | (if $v.suspended == "true" then "true" else "false" end) as $susp
        | ([{d: $v.domain, t: "primary"}]
           + (($v.aliases // []) | map({d: ., t: "alias"})))[]
        | [.d, $app, .t, $type, ($v.php // "?"), $docroot, $branch, $repoflag, $repotext, $susp] | @tsv
    ' | sort -t$'\t' -k1,1)

    local susp_count; susp_count=$(echo "$_aj" | jq '[.[] | select(.suspended == "true")] | length')
    local susp_note=""; [[ "$susp_count" -gt 0 ]] && susp_note=" — ${susp_count} suspended"
    echo ""
    printf "  ${DIM}%d domain(s) across %d app(s) — %d with SSL%s${NC}\n\n" \
        "$total" "$(echo "$_aj" | jq 'length')" "$secured" "$susp_note"
}

domains_command() {
    local sub="${1:-}"
    case "$sub" in
        ""|list|ls) domains_list ;;
        *) error "Unknown: $sub"; echo "Usage: cipi domains"; exit 1 ;;
    esac
}

# ── HELPERS ───────────────────────────────────────────────────

# php.ini settings that take php_admin_flag (On/Off) rather than php_admin_value.
# Kept in step with the `flag` type in lib/ini.sh.
_fpm_pool_flag_keys() {
    cat <<'EOF'
display_errors
log_errors
zlib.output_compression
expose_php
opcache.enable
opcache.enable_cli
opcache.validate_timestamps
EOF
}

_create_fpm_pool() {
    local app="$1" v="$2" fw="${3-}"
    local max_children memory_limit start_servers min_spare max_spare request_timeout basedir
    # A WordPress or Symfony app takes its Git webhook in its own pool: the
    # receiver (lib/cipi-webhook.php, root's) is read from outside its home.
    # So does a Laravel app, on the server's domain (cipi server domain),
    # when it has no cipi/agent, and a custom PHP app that has a webhook. The
    # type comes as $3 from cipi app create, before apps.json has it; a generic
    # PHP app without a webhook has none.
    if [[ $# -lt 3 ]]; then
        fw=$(app_framework "$app")
        if [[ -z "$fw" ]] && app_exists "$app" && [[ "$(app_get "$app" custom)" != "true" ]]; then fw="laravel"; fi
        if [[ -z "$fw" ]] && app_exists "$app" && [[ -n "$(app_get "$app" webhook_token)" ]]; then fw="generic"; fi
    fi
    basedir="/home/${app}/:/var/log/cipi-apps/${app}/:/tmp/:/proc/"
    [[ -n "$fw" ]] && basedir+=":/usr/local/share/cipi/"
    # Within what this server may give a pool (fpm_children_cap, common.sh).
    max_children=$(app_fpm_max_children "$app")
    request_timeout=$(app_request_timeout "$app")
    # Only an *explicit* per-app limit is written into the pool. A pool-level
    # php_admin_value outranks conf.d/99-cipi.ini, so hardcoding the defaults
    # here made `cipi ini set` server-wide look like it did nothing for apps.
    memory_limit=$(vault_read apps.json | jq -r --arg a "$app" '.[$a].limits.memory_limit // empty' 2>/dev/null || true)
    # start, min spare and max spare follow max_children (fpm_pool_spares):
    # small when the pool is, an eighth of it idle at most when it is large.
    read -r start_servers min_spare max_spare <<< "$(fpm_pool_spares "$max_children")"

    # Per-app php.ini overrides (cipi ini set <key>=<value> --app=<app>).
    local overrides="" k val flags
    flags=$(_fpm_pool_flag_keys)
    if [[ -n "$memory_limit" ]]; then
        overrides="${overrides}php_admin_value[memory_limit] = ${memory_limit}"$'\n'
    fi
    local jit_line
    jit_line=$(fpm_pool_jit_line "$app" "$v")
    while IFS=$'\t' read -r k val; do
        [[ -n "$k" ]] || continue
        [[ "$k" == "memory_limit" && -n "$memory_limit" ]] && continue
        # cipi app jit owns JIT for the app; a pool-level buffer size does
        # nothing (PHP_INI_SYSTEM: the FPM master sizes it at start).
        [[ "$k" == "opcache.jit" && -n "$jit_line" ]] && continue
        [[ "$k" == "opcache.jit_buffer_size" ]] && continue
        if grep -qx -- "$k" <<< "$flags"; then
            overrides="${overrides}php_admin_flag[${k}] = ${val}"$'\n'
        else
            overrides="${overrides}php_admin_value[${k}] = ${val}"$'\n'
        fi
    done < <(vault_read apps.json | jq -r --arg a "$app" \
        '(.[$a].ini // {}) | to_entries[] | "\(.key)\t\(.value)"' 2>/dev/null || true)

    cat > "/etc/php/${v}/fpm/pool.d/${app}.conf" <<EOF
[${app}]
user = ${app}
group = ${app}
listen = /run/php/${app}.sock
listen.owner = ${app}
listen.group = www-data
listen.mode = 0660
pm = dynamic
pm.max_children = ${max_children}
pm.start_servers = ${start_servers}
pm.min_spare_servers = ${min_spare}
pm.max_spare_servers = ${max_spare}
pm.max_requests = 500
request_terminate_timeout = ${request_timeout}
php_admin_value[open_basedir] = ${basedir}
php_admin_value[error_log] = /home/${app}/logs/php-fpm-error.log
php_admin_flag[log_errors] = on
$(fpm_pool_hardening "$v")
EOF
    # Appended after the heredoc, not inside it: a heredoc only ends on a line
    # holding the delimiter *alone*, so the old `${overrides}EOF` never closed
    # it — the body ran on and swallowed the next function whole.
    if [[ -n "$overrides" ]]; then
        printf '%s' "$overrides" >> "/etc/php/${v}/fpm/pool.d/${app}.conf"
    fi
    if [[ -n "$jit_line" ]]; then
        printf '%s\n' "$jit_line" >> "/etc/php/${v}/fpm/pool.d/${app}.conf"
    fi
    # Functions disabled for this app (cipi ini disable add … --app=, #617):
    # PHP-FPM adds them to what php.ini disables, in this pool only.
    local disabled
    disabled=$(vault_read apps.json | jq -r --arg a "$app" \
        '(.[$a].disable_functions // []) | map(select(type == "string" and test("^[a-z_][a-z0-9_]{0,63}$"))) | join(",")' 2>/dev/null || true)
    if [[ -n "$disabled" ]]; then
        printf 'php_admin_value[disable_functions] = %s\n' "$disabled" >> "/etc/php/${v}/fpm/pool.d/${app}.conf"
    fi
    # JIT startable on this FPM while an app on it has JIT (cipi app jit).
    # The caller restarts this FPM after the pool change, which loads it.
    jit_fpm_global_sync "$v" "$app" >/dev/null || warn "Could not update $(jit_fpm_global_file "$v")"
    # The pool's error log, there before its first error (see app_php_error_log).
    app_php_error_log "$app" || true
    return 0
}

# Nginx location block for Laravel Reverb (WebSockets) when enabled.
#
# The path is a *regex* location, not the bare `location /app` this used to be.
# In nginx a prefix location matches everything that starts with it, so `/app`
# also swallowed `/appointments`, `/apple` and `/application/...` and proxied
# real Laravel routes into Reverb. `~ ^/apps?(/|$)` matches only the two paths
# the Pusher protocol actually uses — `/app/{key}` for the WebSocket handshake
# and `/apps/{id}/...` for the HTTP API the application broadcasts through —
# and, being a regex written before `location ~ \.php$`, it is the one nginx
# picks for those. An app that has its own `/app` or `/apps` route cannot use
# Reverb behind the same domain: the protocol fixes these paths.
#
# proxy_read_timeout has to sit above Reverb's ping interval (60s by default).
# An idle connection sees traffic only when Reverb pings it, so the 60s this
# block used to carry was a coin flip on every idle client. Reverb prunes the
# connections that stop answering its pings, so it — not nginx — is what reaps
# dead clients here.

# Keep cipi.yml / cipi.yaml and the per-environment cipi-<env>.yml off the
# public web. Custom apps serve htdocs/ (or a subdirectory) as the document
# root, so a committed file would otherwise be downloadable. Laravel's public/
# already hides the repo root; this is belt and braces for a copy in public/
# or a custom docroot that points at the tree. ~* so Cipi.YML is covered too;
# the path match is anywhere, not only /. Migration 5.8.0 rolls the wider
# pattern into vhosts written before it.
_nginx_cipi_yml_deny_block() {
    cat <<'EOF'
    location ~* /cipi(-[a-z0-9_-]+)?\.ya?ml$ { deny all; }
EOF
}

# Files a web root must never hand out (#618): database dumps, backups and
# editors' copies — a config.php~ or a wp-config.php.bak is the source, with
# its passwords, as text — logs (WordPress's wp-content/debug.log, PHP's
# error_log), ini, dist and lock files, Composer's manifest and credentials
# (auth.json), and PHP under vendor/ or node_modules/ — PHPUnit's
# eval-stdin.php runs whatever it is sent. A 404, not a 403: nothing is said
# to exist. For the vhosts whose web root is the project itself, custom and
# WordPress — Laravel and Symfony serve public/ — and written before the
# locations that run PHP: of the regex locations, nginx takes the first that
# matches. Not .sh: an installer served for `curl … | bash` is a .sh.
_nginx_sensitive_files_block() {
    cat <<'EOF'
    # Never served (#618): dumps, backups, editors' copies, logs, ini/dist/lock files, Composer's files, PHP under vendor/ and node_modules/.
    location ~* (?:\.(?:sql(?:\.(?:gz|bz2|xz|zst|zip))?|bak|old|orig|save|swp|swo|log|ini|dist|lock)|~|/error_log)$ { return 404; }
    location ~* ^/(?:composer\.json|auth\.json)$ { return 404; }
    location ~* (?:^/(?:vendor|node_modules)/.*\.(?:php[0-9]?|phtml|phar)$|/vendor/(?:composer|phpunit)/) { return 404; }
EOF
}

# Vite's build of a Laravel app (public/build/assets): every file is named
# after its content — app-BqKz3Lx9.js — and a new build brings new names, so
# the browser may keep them as long as it likes and asks again for none
# (#618). Only names that carry such a hash (a dash, eight characters with a
# digit, a capital or an underscore among them, a static extension): a build
# set up to keep its names (app.js, app-settings.js) gets no lifetime, nor
# does PHP — it goes where it went. A regex location: a prefix of the app's
# (cipi proxy, cipi redirect, ^~) still wins, and no two can clash. A file
# that is not there goes where it went too (<fallback>). `expires`, not
# add_header: the server's security headers still apply. Directives of the
# app's own that already name /build/assets (cipi nginx edit) are theirs. The
# access log keeps these requests (CrowdSec, metrics).
# Usage: _nginx_build_assets_block <app> <auth_block> <fallback>
_nginx_build_assets_block() {
    local app="$1" auth="${2:-}" fallback="${3:-=404}"
    nginx_custom_get "$app" 2>/dev/null | grep -q '/build/assets' && return 0
    printf '    location ~ "^/build/assets/[^/.][^/]*-(?=[A-Za-z0-9_-]{0,7}[0-9A-Z_])[A-Za-z0-9_-]{8}\\.(?:css|js|mjs|map|woff2?|ttf|otf|eot|svg|png|jpe?g|gif|webp|avif|ico|wasm|mp4|webm|mp3|ogg|wav)$" {\n%s        expires max;\n        try_files $uri %s;\n    }\n' "$auth" "$fallback"
}

_nginx_reverb_location_block() {
    local app="$1"
    local port
    port=$(app_get "$app" reverb_port)
    [[ -z "$port" ]] && return 0
    _ensure_nginx_octane_map
    cat <<EOF
    location ~ ^/apps?(/|\$) {
        proxy_http_version 1.1;
        proxy_set_header Host \$http_host;
        proxy_set_header Scheme \$scheme;
        proxy_set_header SERVER_PORT \$server_port;
        proxy_set_header REMOTE_ADDR \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$connection_upgrade;
        proxy_pass http://127.0.0.1:${port};
        proxy_buffering off;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }
EOF
}

# ── REDIRECTS & PROXY ROUTES (cipi redirect / cipi proxy) ─────
# Rules live in apps.json (.redirect, .redirects[], .proxies[]) and are
# validated on the way in by lib/routes.sh — paths and URLs never contain
# quotes, '$', ';', braces or whitespace — so they are rendered verbatim here.
# Every block is a `location = ` or `location ^~ `, which nginx picks before
# the regex locations (\.php$, dotfiles), so order in the file does not matter.
# With a certificate the whole server block, these included, moves to :443
# (nginx_vhost_apply_tls).

# Regex-escape a validated path (only '.' and '+' of its charset are special).
_routes_regex_escape() {
    local s="$1"
    s="${s//./\\.}"
    s="${s//+/\\+}"
    printf '%s' "$s"
}

# Path redirects. A 'from' ending in '/' is a prefix: /old/x?y → <to>x?y (the
# rest of the raw request URI, query included, is appended). Otherwise it is
# an exact path and the query string is carried over unless 'to' has its own.
_nginx_redirect_location_blocks() {
    local app="$1" rules from to code keep re q
    rules=$(vault_read apps.json | jq -r --arg a "$app" '
        .[$a].redirects // [] | .[] |
        [.from, .to, (.code // 301 | tostring), (if .keep_path == false then "0" else "1" end)] | @tsv
    ' 2>/dev/null) || return 0
    [[ -z "$rules" ]] && return 0
    while IFS=$'\t' read -r from to code keep; do
        [[ -z "$from" || -z "$to" ]] && continue
        if [[ "$from" == */ ]]; then
            if [[ "$keep" == "1" ]]; then
                re=$(_routes_regex_escape "$from")
                printf '    location = %s { return %s "%s"; }\n' "${from%/}" "$code" "$to"
                printf '    location ^~ %s {\n' "$from"
                printf '        if ($request_uri ~ "^%s(.*)$") { return %s "%s$1"; }\n' "$re" "$code" "$to"
                printf '        return %s "%s";\n' "$code" "$to"
                printf '    }\n'
            else
                printf '    location = %s { return %s "%s"; }\n' "${from%/}" "$code" "$to"
                printf '    location ^~ %s { return %s "%s"; }\n' "$from" "$code" "$to"
            fi
        else
            q='$is_args$args'
            [[ "$keep" != "1" || "$to" == *\?* ]] && q=""
            printf '    location = %s { return %s "%s%s"; }\n' "$from" "$code" "$to" "$q"
        fi
    done <<< "$rules"
}

# Prefix reverse proxies (API gateway style). $2 is the app's basic auth block,
# so a protected app stays protected under its proxied prefixes too.
_nginx_proxy_location_blocks() {
    local app="$1" auth_block="${2:-}" rules
    rules=$(vault_read apps.json | jq -r --arg a "$app" '
        .[$a].proxies // [] | .[] |
        [.prefix, .upstream,
         (if .strip_prefix == true then "1" else "0" end),
         (if .preserve_host == true then "1" else "0" end),
         (.timeout // 60 | tostring),
         (if .buffering == false then "0" else "1" end)] | @tsv
    ' 2>/dev/null) || return 0
    [[ -z "$rules" ]] && return 0
    _ensure_nginx_octane_map
    local prefix upstream strip preserve timeout buffering pass host_hdr
    while IFS=$'\t' read -r prefix upstream strip preserve timeout buffering; do
        [[ -z "$prefix" || -z "$upstream" ]] && continue
        pass="$upstream"
        # proxy_pass with a URI part replaces the matched prefix; without one
        # the original URI (prefix included) is passed through untouched.
        if [[ "$strip" == "1" && ! "${upstream#*://}" == */* ]]; then
            pass="${upstream}/"
        fi
        host_hdr='$proxy_host'
        [[ "$preserve" == "1" ]] && host_hdr='$host'
        printf '    location ^~ %s {\n' "$prefix"
        printf '%s' "$auth_block"
        printf '        proxy_http_version 1.1;\n'
        printf '        proxy_set_header Host %s;\n' "$host_hdr"
        printf '        proxy_set_header X-Real-IP $remote_addr;\n'
        printf '        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;\n'
        printf '        proxy_set_header X-Forwarded-Proto $scheme;\n'
        printf '        proxy_set_header X-Forwarded-Host $host;\n'
        [[ "$strip" == "1" ]] && printf '        proxy_set_header X-Forwarded-Prefix %s;\n' "${prefix%/}"
        printf '        proxy_set_header Upgrade $http_upgrade;\n'
        printf '        proxy_set_header Connection $connection_upgrade;\n'
        [[ "$upstream" == https://* ]] && printf '        proxy_ssl_server_name on;\n'
        printf '        proxy_connect_timeout 10s;\n'
        printf '        proxy_read_timeout %ss;\n' "$timeout"
        printf '        proxy_send_timeout %ss;\n' "$timeout"
        [[ "$buffering" == "0" ]] && printf '        proxy_buffering off;\n'
        printf '        proxy_pass %s;\n' "$pass"
        printf '    }\n'
    done <<< "$rules"
}

# ── SUSPEND (offline page) ────────────────────────────────────
# `cipi app suspend <app>` takes a site offline by replacing its vhost with a
# generic static suspension page served with HTTP 503. State lives in apps.json
# ("suspended": "true") and _create_nginx_vhost renders the suspended vhost when
# the flag is set, so suspension survives vhost regeneration (alias/PHP edits)
# and with a certificate the block is served on :443 — HTTPS is covered too. The page is
# shared by all apps and created on demand below.
[[ -z "${SUSPENDED_DIR:-}" ]] && readonly SUSPENDED_DIR="/var/www/cipi-suspended"

# Create (once) the generic static suspension page served to visitors of a
# suspended app. Idempotent — only writes the file when missing.
_ensure_suspended_page() {
    mkdir -p "$SUSPENDED_DIR"
    if [[ ! -f "${SUSPENDED_DIR}/index.html" ]]; then
        cat > "${SUSPENDED_DIR}/index.html" <<'HTML'
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="robots" content="noindex, nofollow">
    <title>Service Temporarily Unavailable</title>
    <style>
        :root { color-scheme: light dark; }
        * { box-sizing: border-box; }
        body {
            margin: 0;
            min-height: 100vh;
            display: flex;
            align-items: center;
            justify-content: center;
            font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
            background: #0f172a;
            color: #e2e8f0;
            padding: 24px;
        }
        .card {
            max-width: 520px;
            width: 100%;
            text-align: center;
            background: #1e293b;
            border: 1px solid #334155;
            border-radius: 16px;
            padding: 48px 40px;
            box-shadow: 0 20px 60px rgba(0, 0, 0, 0.35);
        }
        .badge {
            display: inline-block;
            font-size: 13px;
            letter-spacing: 0.08em;
            text-transform: uppercase;
            color: #fbbf24;
            border: 1px solid #fbbf24;
            border-radius: 999px;
            padding: 4px 14px;
            margin-bottom: 24px;
        }
        h1 { font-size: 26px; margin: 0 0 12px; color: #f8fafc; }
        p { font-size: 16px; line-height: 1.6; margin: 0; color: #94a3b8; }
    </style>
</head>
<body>
    <div class="card">
        <span class="badge">Suspended</span>
        <h1>This site is temporarily unavailable</h1>
        <p>The service for this website has been suspended. Please contact the site administrator or your hosting provider for more information.</p>
    </div>
</body>
</html>
HTML
        chmod 644 "${SUSPENDED_DIR}/index.html"
    fi
    chmod 755 "$SUSPENDED_DIR"
}

# Write the app vhost: the plain-HTTP form, then — when the app has a
# certificate — its HTTPS form (nginx_vhost_apply_tls, lib/common.sh). Every
# regeneration (alias, www, basic auth, redirects, Octane, Reverb, suspend…)
# therefore keeps HTTPS by itself, wildcard and Origin CA certificates too.
# ── Custom nginx directives of an app (cipi nginx show|edit|set|reset) ────
# apps.json holds them (.nginx_custom, base64); the vhost includes the file
# they are written to. An included file is parsed on its own by nginx: a `}`
# in it cannot close the server block, and a block it opens must be closed in
# it — so whatever the text says, it stays inside the app's own server block.
_nginx_custom_dir()  { echo "/etc/nginx/cipi-custom"; }
_nginx_custom_file() { echo "$(_nginx_custom_dir)/${1}.conf"; }

# The directives as text; nothing when the app has none.
nginx_custom_get() {
    local b
    b=$(app_get "$1" nginx_custom)
    [[ -n "$b" ]] || return 0
    printf '%s' "$b" | base64 -d 2>/dev/null || true
}

# What the app's directives give <directive> in the server block itself — not
# inside a block of their own (a location, an if). Read as nginx reads them:
# a statement ends at ; { or }, a # starts a comment where a word would start,
# and none of those counts inside quotes. Prints the arguments of the first
# one; false when there is none.
nginx_custom_value() {   # <app> <directive>
    nginx_custom_get "$1" 2>/dev/null | awk -v d="$2" '
        BEGIN { depth = 0; q = ""; stmt = ""; esc = 0; found = 0 }
        {
            n = length($0)
            for (i = 1; i <= n; i++) {
                c = substr($0, i, 1)
                if (q != "") {
                    if (esc) esc = 0
                    else if (c == "\\") esc = 1
                    else if (c == q) q = ""
                    stmt = stmt c
                    continue
                }
                if (c == "#" && (stmt == "" || stmt ~ /[[:space:]]$/)) break
                if (c == "\"" || c == "\047") { q = c; stmt = stmt c; continue }
                if (c == ";" || c == "{" || c == "}") {
                    if (c == ";" && depth == 0 && !found && stmt ~ ("^[[:space:]]*" d "[[:space:]]")) {
                        v = stmt
                        sub("^[[:space:]]*" d "[[:space:]]+", "", v); sub(/[[:space:]]+$/, "", v)
                        print v; found = 1
                    }
                    if (c == "{") depth++
                    else if (c == "}" && depth > 0) depth--
                    stmt = ""
                    continue
                }
                stmt = stmt c
            }
            stmt = stmt " "
        }
        END { exit !found }'
}
nginx_custom_sets() { nginx_custom_value "$1" "$2" >/dev/null; }   # <app> <directive>

# Write the app's file and print the `include` line for its vhost. Without
# directives: remove the file, print nothing.
nginx_custom_render() {
    local app="$1" dir file text
    dir=$(_nginx_custom_dir); file=$(_nginx_custom_file "$app")
    text=$(nginx_custom_get "$app"; printf x); text="${text%x}"
    if [[ -z "${text//[[:space:]]/}" ]]; then
        rm -f "$file" 2>/dev/null || true
        return 0
    fi
    mkdir -p "$dir" 2>/dev/null && chmod 755 "$dir" 2>/dev/null || return 1
    if printf '%s\n' "${text%$'\n'}" > "${file}.tmp" 2>/dev/null && chmod 644 "${file}.tmp" && mv -f "${file}.tmp" "$file"; then
        printf '    include %s;\n' "$file"
        return 0
    fi
    rm -f "${file}.tmp" 2>/dev/null || true
    return 1
}

_create_nginx_vhost() {
    local rc=0
    _create_nginx_vhost_http "$@" || rc=$?
    # An app with a shield (lib/shield.sh): the maps of its rules go at the
    # top of the vhost just written. One file, written whole — nginx never
    # has the rules without the maps, whichever way the writer returned.
    declare -f shield_vhost_finish >/dev/null 2>&1 && shield_vhost_finish "$1"
    [[ $rc -eq 0 ]] || return $rc
    # An app with the Optimizer on (lib/optimizer.sh): its lines go into the
    # vhost just written — who the app is, its redirects and languages, the
    # engine in each location that answers.
    if [[ -f "${CIPI_LIB}/optimizer.sh" ]] && vault_read apps.json 2>/dev/null | jq -e --arg a "$1" '.[$a].optimizer.enabled == true' >/dev/null 2>&1; then
        declare -f optimizer_vhost_finish >/dev/null 2>&1 || source "${CIPI_LIB}/optimizer.sh"
        optimizer_vhost_finish "$1" || warn "Could not add the Optimizer's lines to the vhost of '${1}' — its pages are the app's own"
    fi
    # On the Cloudflare tunnel: the visitor's address, in every server block —
    # unless the app's own directives say where it is (cipi nginx edit).
    if app_on_cf_tunnel "$1" && ! nginx_custom_sets "$1" real_ip_header && ! nginx_custom_sets "$1" set_real_ip_from; then
        local realip; realip=$(tunnel_realip_line)
        sed -i "/^    server_name /a\\
${realip//$'\n'/\\$'\n'}" "/etc/nginx/sites-available/${1}" || warn "The visitor's address was not added to the vhost of '${1}'"
    fi
    _nginx_vhost_tls "$1"
    # Request times in the access logs (cipi traffic timing on): the vhost
    # just written logs them like the others.
    if declare -f nginx_timing_enabled >/dev/null 2>&1 && nginx_timing_enabled; then nginx_vhost_timing "/etc/nginx/sites-available/${1}" on || true; fi
    # This vhost's names may have just gained or lost HTTPS under another
    # app's wildcard, or its wildcard come or go (lib/common.sh).
    declare -f nginx_wildcard_guard_sync >/dev/null 2>&1 && nginx_wildcard_guard_sync
    return 0
}

# HTTPS for the vhost just written, from the app's certificate. No certificate:
# the vhost stays HTTP-only. HTTP is redirected to HTTPS unless the app opted
# out (force_https "false") or is published through the Cloudflare tunnel.
_nginx_vhost_tls() {
    local app="$1" vhost="/etc/nginx/sites-available/${1}" files cert key mode="redirect"
    files=$(app_tls_files "$app") || return 0
    IFS=$'\t' read -r cert key <<< "$files"
    if [[ "$(app_get "$app" force_https)" == "false" ]] || app_on_cf_tunnel "$app"; then
        mode="plain"
    fi
    if ! nginx_ensure_ssl_snippet; then
        warn "Could not write ${CIPI_NGINX_SSL_SNIPPET} — '${app}' is served over HTTP only"
        return 0
    fi
    if ! nginx_vhost_apply_tls "$vhost" "$cert" "$key" "$mode" "/var/log/cipi-apps/${app}"; then
        warn "Could not add HTTPS to ${vhost} — '${app}' is served over HTTP only"
    fi
    return 0
}

# WordPress' own files for the sites of a network in folders (#678): their
# addresses begin with the site's folder (/one/wp-login.php), and there is no
# such file. The folder is taken off, where nothing is there by that name; the
# request WordPress reads is the visitor's, folder included, so it knows the
# site. Written from the rules of WordPress' own documentation, for
# WordPress' files only, not every address with "/wp-" in it.
# First in the server block and without `last`, which would skip what comes
# after: the shield's rules on /wp-admin/* and /wp-login.php, and the location
# that refuses a .php in the uploads, hold under a site's folder too.
#   root: WordPress in the document root. wp: in its /wp/, with the content in
#   /app/ (Bedrock) or /content/ (Radicle). There the network's own pages are
#   asked for without /wp/ on the main site as well (/wp-admin/network/).
_nginx_wp_network_block() {   # <root|wp>
    echo "    # The sites of a WordPress network in folders (cipi wp <app> multisite)."
    echo '    if (!-e $request_filename) {'
    echo '        rewrite ^(.*)/wp-admin$ $1/wp-admin/ permanent;'
    if [[ "$1" == wp ]]; then
        echo '        rewrite "^(?:/[^/]+)?(/wp-(?:admin|includes)/.*|/(?:wp-[a-z-]+|xmlrpc)\.php)$" /wp$1;'
        echo '        rewrite "^/[^/]+(/(?:wp|app|content)/.*)$" $1;'
    else
        echo '        rewrite "^/[^/]+(/wp-(?:admin|includes|content)/.*|/[^/]+\.php)$" $1;'
    fi
    echo '    }'
}

_create_nginx_vhost_http() {
    local app="$1" domain="$2" v="$3"
    # access_log / error_log go to /var/log/cipi-apps/<app> (root's directory:
    # see app_log_dir in common.sh). nginx refuses a configuration whose log
    # directory is missing, so it is made here, before any vhost is written.
    app_log_dir_ensure "$app" || warn "Could not create $(app_log_dir "$app") — nginx will refuse the vhost of '${app}' until it exists"
    app_log_links_default "$app"
    local names aliases_raw vhost_type docroot
    if [[ $# -ge 4 ]]; then
        aliases_raw="${4:-}"
    else
        aliases_raw=$(vault_read apps.json | jq -r --arg a "$app" --arg d "$domain" '.[$a].aliases // [] | map(select(. != $d)) | .[]' 2>/dev/null || true)
    fi
    if [[ $# -ge 5 && -n "${5:-}" ]]; then
        vhost_type="${5}"
        docroot="${6:-}"
    else
        if [[ -n "$(app_framework "$app")" ]]; then
            # WordPress, Symfony (lib/frameworks.sh): served from the release.
            vhost_type=$(app_framework "$app")
            docroot=$(app_get "$app" docroot)
        elif [[ "$(app_get "$app" custom)" == "true" ]]; then
            vhost_type="custom"
            docroot=$(app_get "$app" docroot)
        else
            vhost_type="laravel"; docroot=""
        fi
    fi
    names=$(echo -e "${domain}\n${aliases_raw}" | grep -v '^[[:space:]]*$' | awk '!seen[$0]++' | tr '\n' ' ' | sed 's/ $//')

    # Suspended app (cipi app suspend <app>): override the vhost with a generic
    # static page returned as HTTP 503 for every request. The ACME challenge path
    # is kept reachable so SSL issuance/renewal keeps working while suspended.
    # With a certificate this block is served on :443, so HTTPS is suspended too.
    if [[ "$(app_get "$app" suspended)" == "true" ]]; then
        _ensure_suspended_page
        cat > "/etc/nginx/sites-available/${app}" <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name ${names};
    root ${SUSPENDED_DIR};
    access_log /var/log/cipi-apps/${app}/nginx-access.log;
    error_log /var/log/cipi-apps/${app}/nginx-error.log;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Cache-Control "no-store, no-cache, must-revalidate" always;
    location ^~ /.well-known/acme-challenge/ {
        default_type "text/plain";
        try_files \$uri =404;
    }
    location / {
        return 503;
    }
    error_page 503 /index.html;
    location = /index.html { internal; }
}
EOF
        return 0
    fi

    # HTTP basic auth (cipi basicauth enable <app>). Injected into the app's
    # location blocks — NOT at server level — so that certbot's auto-generated
    # ACME challenge location (exact match, inherits from server) stays public
    # and SSL issue/renewal keeps working. With a certificate the block, these
    # locations included, is served on :443, so HTTPS is protected too.
    local auth_block=""
    if [[ "$(app_get "$app" basic_auth)" == "true" ]] && [[ -f "/etc/nginx/cipi-basicauth/${app}.htpasswd" ]]; then
        auth_block="        auth_basic \"Restricted\";
        auth_basic_user_file /etc/nginx/cipi-basicauth/${app}.htpasswd;
"
    fi

    # cipi/agent behind basic auth (5.11.0): its routes (/cipi/webhook,
    # /cipi/health, /cipi/mcp, /cipi/db…) answer with their own bearer tokens
    # and signed URLs, and a Git provider or an MCP client cannot send the
    # site's basic auth. So when the live release has the agent, its prefix gets
    # a location of its own without auth_basic — and only that prefix.
    local agent_prefix=""
    if [[ -n "$auth_block" ]]; then
        agent_prefix=$(_basicauth_agent_prefix "$app" 2>/dev/null || true)
    fi

    # Path redirects and prefix proxies (cipi redirect add / cipi proxy add).
    local route_blocks="" redirect_blocks proxy_blocks
    redirect_blocks=$(_nginx_redirect_location_blocks "$app")
    proxy_blocks=$(_nginx_proxy_location_blocks "$app" "$auth_block")
    [[ -n "$redirect_blocks" ]] && route_blocks+="${redirect_blocks}"$'\n'
    [[ -n "$proxy_blocks" ]] && route_blocks+="${proxy_blocks}"$'\n'
    # Lambda routes (cipi serverless, offload mode): only for an app that has
    # them, and only once a version is live — lib/serverless.sh is not even
    # read for the others.
    if vault_read apps.json 2>/dev/null | jq -e --arg a "$app" '(.[$a].serverless.routes // []) | length > 0' >/dev/null 2>&1; then
        # shellcheck source=/dev/null
        declare -f serverless_nginx_blocks >/dev/null 2>&1 || source "${CIPI_LIB}/serverless.sh"
        local lambda_blocks
        lambda_blocks=$(serverless_nginx_blocks "$app" "$auth_block")
        [[ -n "$lambda_blocks" ]] && route_blocks+="${lambda_blocks}"$'\n'
    fi

    # The app's own directives (cipi nginx edit <app>): a file of their own,
    # included in the server block of every kind of vhost. They are kept in
    # apps.json like the rules above, so they come back at every regeneration.
    local custom_include=""
    declare -f nginx_custom_render >/dev/null 2>&1 && custom_include=$(nginx_custom_render "$app" || true)
    [[ -n "$custom_include" ]] && route_blocks+="${custom_include}"$'\n'

    # The app's shield (cipi shield <app>): rate limits, IP rules, blocked
    # paths, refused user agents, the WAF. First in the server block — what is
    # refused is refused before a redirect or a proxy is looked at. Only for
    # an app that has one: lib/shield.sh is not even read for the others.
    if vault_read apps.json 2>/dev/null | jq -e --arg a "$app" '.[$a].shield != null' >/dev/null 2>&1; then
        # shellcheck source=/dev/null
        declare -f shield_render >/dev/null 2>&1 || source "${CIPI_LIB}/shield.sh"
        local shield_blocks
        shield_blocks=$(shield_render "$app" || true)
        [[ -n "$shield_blocks" ]] && route_blocks="${shield_blocks}"$'\n'"${route_blocks}"
    fi

    # A network of sites in folders (cipi wp <app> multisite folders): before
    # the shield, whose rule on /wp-admin/* is then for every site's.
    local wp_network=""
    case "$vhost_type:$(app_get "$app" wp_multisite)" in
        wordpress:folders*)
            # shellcheck source=/dev/null
            declare -f fw_wp_reads_dotenv >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
            if fw_wp_reads_dotenv "$docroot"; then wp_network=$(_nginx_wp_network_block wp); else wp_network=$(_nginx_wp_network_block root); fi ;;
        custom:folders)    wp_network=$(_nginx_wp_network_block root) ;;
        custom:folders-wp) wp_network=$(_nginx_wp_network_block wp) ;;
    esac
    [[ -z "$wp_network" ]] || route_blocks="${wp_network}"$'\n'"${route_blocks}"

    # client_max_body_size: the 256M of every vhost, unless the app's own
    # directives set it for the server block — the directive twice there is
    # "directive is duplicate" to nginx, and `cipi nginx edit` refused the
    # very line its template proposes (#634). One inside a location of the
    # app's own is no duplicate, and leaves this line where it is.
    local body_line="    client_max_body_size 256M;"$'\n'
    if nginx_custom_sets "$app" client_max_body_size; then body_line=""; fi
    # What nginx waits for the app's answer: as long as its PHP-FPM pool lets
    # a request run (cipi app limits <app> --request-timeout=, 300 by default).
    local req_timeout; req_timeout=$(app_request_timeout "$app")

    # App-wide redirect (cipi redirect set <app> --to=URL). Every name of the
    # app answers with a redirect, www host included, so there is one hop only.
    # Path redirects and proxies stay live — they are more specific than
    # `location /` — which lets a moved site keep e.g. /api/ where it was.
    # ACME stays public so the certificate of the old name keeps renewing.
    local app_redirect
    app_redirect=$(vault_read apps.json | jq -r --arg a "$app" '
        .[$a].redirect // {} | select(.enabled == true and (.to // "") != "") |
        [.to, (.code // 301 | tostring), (if .keep_path == false then "0" else "1" end)] | @tsv
    ' 2>/dev/null || true)
    if [[ -n "$app_redirect" ]]; then
        local r_to r_code r_keep r_target
        IFS=$'\t' read -r r_to r_code r_keep <<< "$app_redirect"
        r_target="$r_to"
        [[ "$r_keep" == "1" ]] && r_target="${r_to%/}\$request_uri"
        cat > "/etc/nginx/sites-available/${app}" <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name ${names};
    access_log /var/log/cipi-apps/${app}/nginx-access.log;
    error_log /var/log/cipi-apps/${app}/nginx-error.log;
    location ^~ /.well-known/acme-challenge/ {
        default_type "text/plain";
        root /var/www/html;
        try_files \$uri =404;
    }
${route_blocks}    location / {
        return ${r_code} "${r_target}";
    }
}
EOF
        return 0
    fi

    # WWW canonical redirect (cipi www force-to-root|force-from-root). Emits a
    # dedicated server block for the non-canonical host; the app block keeps the
    # remaining names. ACME stays public on the redirect host. With a
    # certificate both blocks move to :443, so HTTPS inherits the same redirect.
    local www_redirect_block="" www_mode
    www_mode=$(app_get "$app" www_redirect)
    if [[ "$www_mode" == "to-root" || "$www_mode" == "from-root" ]]; then
        local canonical redirect_from redir_scheme
        _www_resolve_pair "$domain"
        if [[ "$www_mode" == "to-root" ]]; then
            canonical="$WWW_PAIR_APEX"
            redirect_from="$WWW_PAIR_HOST"
        else
            canonical="$WWW_PAIR_HOST"
            redirect_from="$WWW_PAIR_APEX"
        fi
        # Drop the redirect host from the app server_name list.
        names=$(echo "$names" | tr ' ' '\n' | grep -vxF "$redirect_from" | grep -v '^[[:space:]]*$' | awk '!seen[$0]++' | tr '\n' ' ' | sed 's/ $//')
        if [[ -z "$names" ]]; then
            names="$canonical"
        fi
        redir_scheme="http"
        app_has_tls "$app" && redir_scheme="https"
        www_redirect_block=$(cat <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name ${redirect_from};
    access_log /var/log/cipi-apps/${app}/nginx-access.log;
    error_log /var/log/cipi-apps/${app}/nginx-error.log;
    location ^~ /.well-known/acme-challenge/ {
        default_type "text/plain";
        root /var/www/html;
        try_files \$uri =404;
    }
    location / {
        return 301 ${redir_scheme}://${canonical}\$request_uri;
    }
}
EOF
)
        # $(…) drops trailing newlines: without these the app block would open
        # on the same line ("}server {"), which nginx reads but nothing else does.
        www_redirect_block+=$'\n\n'
    fi

    if [[ "$(app_get "$app" runtime)" == "node" ]]; then
        declare -f _node_nginx_vhost >/dev/null 2>&1 || source "${CIPI_LIB}/node.sh"
        _node_nginx_vhost "$app" "$names" "$www_redirect_block" "$auth_block" "$route_blocks" "$(_nginx_cipi_yml_deny_block)"
        return 0
    fi

    # The page cache (cipi cache <app> on): the app's zone, and the lines
    # that go in the server block and in the location that reaches PHP. All
    # empty while it is off. Written at every regeneration, like the rest.
    local cache_header="" cache_fpm="" cache_proxy=""
    declare -f cache_render >/dev/null 2>&1 || source "${CIPI_LIB}/cache.sh" 2>/dev/null || true
    if declare -f cache_render >/dev/null 2>&1; then
        if cache_render "$app"; then
            cache_header="$CACHE_HEADER_LINE"; cache_fpm="$CACHE_FPM_BLOCK"; cache_proxy="$CACHE_PROXY_BLOCK"
        else
            warn "Could not write the page cache of '${app}' — its vhost is written without it"
        fi
    fi

    local root_path="/home/${app}/current"
    if [[ "$vhost_type" == "custom" ]]; then
        root_path="/home/${app}/htdocs"
        [[ -n "$docroot" ]] && root_path="${root_path}/${docroot}"
    else
        [[ -n "$docroot" ]] && root_path="${root_path}/${docroot}"
    fi
    # The Git webhook of a WordPress or Symfony app (lib/cipi-webhook.php).
    local fw_webhook=""
    if [[ "$vhost_type" == "wordpress" || "$vhost_type" == "symfony" ]]; then
        declare -f fw_nginx_webhook_location >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
        fw_webhook=$(fw_nginx_webhook_location "$app")$'\n'
    fi

    local octane_server octane_port
    octane_server=$(app_get "$app" octane)
    octane_port=$(app_get "$app" octane_port)
    # Octane goes through an upstream whose backup is the app's PHP-FPM pool:
    # while the Octane server restarts at a deploy, requests are answered by
    # the same release over PHP-FPM instead of nginx's 502 (lib/common.sh).
    local octane_target="127.0.0.1:${octane_port}"
    if [[ -n "$octane_server" && -n "$octane_port" && "$vhost_type" != "custom" \
          && "$vhost_type" != "wordpress" && "$vhost_type" != "symfony" ]]; then
        if nginx_octane_upstream_write "$app" "$octane_port"; then
            octane_target=$(nginx_octane_upstream_name "$app")
        else
            warn "Could not write the Octane upstream of '${app}' — a deploy may answer 502 while Octane restarts"
        fi
    else
        nginx_octane_upstream_remove "$app"
    fi
    local reverb_block="" cipi_yml_deny="" sensitive_deny build_assets=""
    reverb_block=$(_nginx_reverb_location_block "$app")
    cipi_yml_deny=$(_nginx_cipi_yml_deny_block)
    # $(…) drops the trailing newline the next location needs.
    sensitive_deny=$(_nginx_sensitive_files_block)$'\n'
    if [[ "$vhost_type" == "laravel" ]]; then
        # A missing build file goes where it always went: Octane, or index.php.
        local build_fallback='/index.php?$query_string'
        [[ -n "$octane_server" && -n "$octane_port" ]] && build_fallback='@octane'
        build_assets=$(_nginx_build_assets_block "$app" "$auth_block" "$build_fallback")
        [[ -n "$build_assets" ]] && build_assets+=$'\n'
    fi

    # The PHP files this app runs (cipi php entry): every .php under the
    # document root, or the ones named and no other — the rest answer 404.
    # Written into the Laravel and the custom vhost below; the regex with the
    # names comes first, and a regex location is the first that matches.
    local php_location='location ~ \.php$ {' php_others="" php_entry
    php_entry=$(app_php_entry "$app")
    # path_info: an application whose addresses go on after the file — /api/http.php/tickets
    # (osTicket), /static.php/skins/… (Roundcube). Set by cipi marketplace.
    local php_end='$' php_split=""
    if [[ "$vhost_type" == "custom" && "$(app_get "$app" path_info)" == "true" ]]; then
        php_end='(?:/|$)'; php_location='location ~ [^/]\.php(?:/|$) {'
        php_split='        fastcgi_split_path_info ^(.+?\.php)(/.*)$;
        if (!-f $document_root$fastcgi_script_name) { return 404; }
        fastcgi_param PATH_INFO $fastcgi_path_info;
'
    fi
    if [[ -n "$php_entry" ]]; then
        php_location="# PHP runs from these files alone (cipi php entry ${app}): ${php_entry//,/, }
    location ~ ^/($(php_entry_regex "$php_entry"))${php_end} {"
        php_others='    location ~ \.php'"${php_end}"' { return 404; }
'
    fi
    # Custom: the files never served (#618) come before the location that runs
    # every .php — or, with a list, right after it: a file the operator named
    # (cipi php entry) runs even under vendor/, and nothing else does.
    local sens_before="$sensitive_deny" sens_after=""
    [[ -n "$php_entry" ]] && { sens_before=""; sens_after="$sensitive_deny"; }

    # $(…) drops the trailing newline the next location needs.
    local agent_block=""
    if [[ -n "$agent_prefix" ]]; then
        if [[ -n "$octane_server" && -n "$octane_port" ]]; then
            agent_block=$(_basicauth_agent_location "$app" "$agent_prefix" octane "$octane_target")
        else
            agent_block=$(_basicauth_agent_location "$app" "$agent_prefix" fpm)
        fi
        agent_block+=$'\n'
    fi

    if [[ "$vhost_type" == "wordpress" ]]; then
        # WordPress from the release: every path WordPress does not find as a
        # file goes to index.php; robots.txt too, which WordPress writes
        # itself. Nothing in the uploads runs as PHP — classic or Bedrock, and
        # Radicle, whose content folder (/content) is named in its own vhost
        # only: the vhost of an app that exists is written as it was.
        local wp_uploads="wp-content|app"
        declare -f fw_wp_layout >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
        [[ "$(fw_wp_layout "$docroot")" == "radicle" ]] && wp_uploads+="|content"
        cat > "/etc/nginx/sites-available/${app}" <<EOF
${www_redirect_block}server {
    listen 80;
    listen [::]:80;
    server_name ${names};
    root ${root_path};
    index index.php index.html;
    access_log /var/log/cipi-apps/${app}/nginx-access.log;
    error_log /var/log/cipi-apps/${app}/nginx-error.log;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
${cache_header}${body_line}${fw_webhook}${route_blocks}    location / {
${auth_block}        try_files \$uri \$uri/ /index.php?\$args;
    }
${sensitive_deny}    location ~* ^/(?:${wp_uploads})/uploads/.*\.(?:php[0-9]?|phtml|phar)$ { deny all; }
    location ~ \.php$ {
${auth_block}        try_files \$uri =404;
        fastcgi_pass unix:/run/php/${app}.sock;
        fastcgi_param SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;
        include fastcgi_params;
        fastcgi_hide_header X-Powered-By;
        fastcgi_read_timeout ${req_timeout};
${cache_fpm}    }
${cipi_yml_deny}    location ~ /\.(?!well-known) { deny all; }
    location = /favicon.ico { access_log off; log_not_found off; }
    location = /robots.txt  { access_log off; log_not_found off; try_files \$uri /index.php?\$args; }
}
EOF
    elif [[ "$vhost_type" == "symfony" ]]; then
        # Symfony's front controller, as its documentation writes it: every
        # path that is not a file goes to index.php, and no other .php is run.
        # The real path of the release: `current` is a symlink.
        cat > "/etc/nginx/sites-available/${app}" <<EOF
${www_redirect_block}server {
    listen 80;
    listen [::]:80;
    server_name ${names};
    root ${root_path};
    access_log /var/log/cipi-apps/${app}/nginx-access.log;
    error_log /var/log/cipi-apps/${app}/nginx-error.log;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
${cache_header}${body_line}${fw_webhook}${route_blocks}    location / {
${auth_block}        try_files \$uri /index.php\$is_args\$args;
    }
    location ~ ^/index\.php(/|$) {
${auth_block}        fastcgi_pass unix:/run/php/${app}.sock;
        fastcgi_split_path_info ^(.+\.php)(/.*)$;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;
        fastcgi_param DOCUMENT_ROOT \$realpath_root;
        fastcgi_hide_header X-Powered-By;
        fastcgi_read_timeout ${req_timeout};
        internal;
${cache_fpm}    }
    location ~ \.php$ { return 404; }
${cipi_yml_deny}    location ~ /\.(?!well-known) { deny all; }
    location = /favicon.ico { access_log off; log_not_found off; }
    location = /robots.txt  { access_log off; log_not_found off; }
}
EOF
    elif [[ "$vhost_type" == "custom" ]]; then
        cat > "/etc/nginx/sites-available/${app}" <<EOF
${www_redirect_block}server {
    listen 80;
    listen [::]:80;
    server_name ${names};
    root ${root_path};
    index index.html index.php ${APP_COMING_SOON_FILE};
    access_log /var/log/cipi-apps/${app}/nginx-access.log;
    error_log /var/log/cipi-apps/${app}/nginx-error.log;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
${cache_header}${body_line}${reverb_block}${route_blocks}    location / {
${auth_block}        try_files \$uri \$uri/ /index.php?\$args;
    }
${sens_before}    ${php_location}
${auth_block}${php_split}        fastcgi_pass unix:/run/php/${app}.sock;
        fastcgi_param SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;
        include fastcgi_params;
        fastcgi_hide_header X-Powered-By;
        fastcgi_read_timeout ${req_timeout};
${cache_fpm}    }
${sens_after}${php_others}${cipi_yml_deny}    location ~ /\.(?!well-known) { deny all; }
    location = /favicon.ico { access_log off; log_not_found off; }
    location = /robots.txt  { access_log off; log_not_found off; }
    error_page 404 /404.html;
}
EOF
    elif [[ -n "$octane_server" && -n "$octane_port" ]]; then
        _ensure_nginx_octane_map
        cat > "/etc/nginx/sites-available/${app}" <<EOF
${www_redirect_block}server {
    listen 80;
    listen [::]:80;
    server_name ${names};
    root /home/${app}/current/public;
    index index.php;
    access_log /var/log/cipi-apps/${app}/nginx-access.log;
    error_log /var/log/cipi-apps/${app}/nginx-error.log;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
${cache_header}${body_line}${agent_block}${reverb_block}${route_blocks}${build_assets}    location /index.php {
${auth_block}        try_files /not_exists @octane;
    }
    location / {
${auth_block}        try_files \$uri \$uri/ @octane;
    }
    location @octane {
${auth_block}        set \$suffix "";
        if (\$uri = /index.php) {
            set \$suffix ?\$query_string;
        }
        proxy_http_version 1.1;
        proxy_set_header Host \$http_host;
        proxy_set_header Scheme \$scheme;
        proxy_set_header SERVER_PORT \$server_port;
        proxy_set_header REMOTE_ADDR \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$connection_upgrade;
        proxy_pass http://${octane_target}\$suffix;
        # A request that never reached Octane (restarting) goes to PHP-FPM;
        # one that did is never sent twice, nor one Octane is slow to answer.
        proxy_next_upstream error;
        proxy_read_timeout ${req_timeout};
${cache_proxy}    }
${cipi_yml_deny}    location ~ /\.(?!well-known) { deny all; }
    location = /favicon.ico { access_log off; log_not_found off; }
    location = /robots.txt  { access_log off; log_not_found off; }
    error_page 404 /index.php;
}
EOF
    else
        cat > "/etc/nginx/sites-available/${app}" <<EOF
${www_redirect_block}server {
    listen 80;
    listen [::]:80;
    server_name ${names};
    root /home/${app}/current/public;
    index index.php;
    access_log /var/log/cipi-apps/${app}/nginx-access.log;
    error_log /var/log/cipi-apps/${app}/nginx-error.log;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
${cache_header}${body_line}${agent_block}${reverb_block}${route_blocks}${build_assets}    location / {
${auth_block}        try_files \$uri \$uri/ /index.php?\$query_string;
    }
    ${php_location}
${auth_block}        fastcgi_pass unix:/run/php/${app}.sock;
        fastcgi_param SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;
        include fastcgi_params;
        fastcgi_hide_header X-Powered-By;
        fastcgi_read_timeout ${req_timeout};
${cache_fpm}    }
${php_others}${cipi_yml_deny}    location ~ /\.(?!well-known) { deny all; }
    location = /favicon.ico { access_log off; log_not_found off; }
    location = /robots.txt  { access_log off; log_not_found off; }
    error_page 404 /index.php;
}
EOF
    fi
}


# Deploy-config defaults (apps.json). Missing key = enabled / default.
_deploy_cfg_bool() {
    # $1=app $2=key $3=default true|false — echoes true|false
    local app="$1" key="$2" def="${3:-true}" val
    val=$(app_get "$app" "$key")
    if [[ -z "$val" ]]; then echo "$def"; return; fi
    [[ "$val" == "false" || "$val" == "0" ]] && echo "false" || echo "true"
}

_deploy_cfg_keep_releases() {
    local app="$1" kr
    kr=$(app_get "$app" keep_releases)
    [[ -z "$kr" ]] && kr=5
    [[ "$kr" =~ ^[0-9]+$ ]] && (( kr >= 1 && kr <= 20 )) || kr=5
    echo "$kr"
}

# Validate a single extra artisan token (name only, no args/shell).
_deploy_cfg_valid_artisan() {
    local c="$1"
    [[ "$c" =~ ^[a-zA-Z0-9:_-]+$ ]] || return 1
    [[ "${c,,}" == "tinker" ]] && return 1
    return 0
}

# Build PHP run() lines for extra_artisan (JSON array in apps.json).
_deploy_cfg_extra_artisan_body() {
    local app="$1" cmd force
    while IFS= read -r cmd; do
        [[ -z "$cmd" ]] && continue
        _deploy_cfg_valid_artisan "$cmd" || continue
        force=""
        case "$cmd" in
            db:seed|migrate|migrate:*|db:wipe) force=" --force" ;;
        esac
        printf "    run('{{bin/php}} {{release_path}}/artisan %s%s');\n" "$cmd" "$force"
    done < <(vault_read apps.json | jq -r --arg a "$app" '.[$a].extra_artisan // [] | .[]?' 2>/dev/null || true)
}

# bluegreen | recreate, from what --switch takes; 1 for anything else.
_app_switch_normalize() {   # <value>
    case "${1:-}" in
        bluegreen|blue-green|blue/green|default) echo bluegreen ;;
        recreate|stop-start|stop-then-start)     echo recreate ;;
        *) return 1 ;;
    esac
}

# The shared directories of an app with releases (lib/common.sh): the hook in
# its recipe, and the list the hook reads at each deploy.
_deployer_shared_hook() {   # <app>
    local rc=0
    deployer_shared_ensure_hook "$1" || rc=$?
    [[ $rc -eq 1 ]] && warn "Shared directories hook not added to /home/${1}/.deployer/deploy.php (edited by hand?)"
    shared_dirs_recipe_write "$1" || warn "Could not write /home/${1}/.deployer/shared.json"
    return 0
}

# Deployer: dedicated template per app type (lib/deployer/{laravel,custom}.php)
_create_deployer_config_from_template() {
    local type="$1" an="$2" repo="$3" branch="$4" v="$5"
    local dh="/home/${an}"
    local tpl="${CIPI_LIB}/deployer/${type}.php"
    [[ -f "$tpl" ]] || { error "Deployer template not found: $tpl"; return 1; }
    # ~/.deployer and deploy.php are made and written by the app user (app_as
    # in common.sh): the recipe is built here, in root's memory, and handed
    # over whole. Root wrote it in place and then ran chown -R on the
    # directory — on every regeneration, to whatever deploy.php was.
    app_mkdir "$an" "${dh}/.deployer"

    local repo_safe branch_safe
    repo_safe=$(printf '%s' "$repo" | sed 's/\\/\\\\/g; s/&/\\&/g')
    branch_safe=$(printf '%s' "$branch" | sed 's/\\/\\\\/g; s/&/\\&/g')

    # Node apps: releases + blue/green switch (lib/deployer/node.php)
    if [[ "$type" == "node" ]]; then
        sed -e "s|__CIPI_APP_USER__|$an|g" \
            -e "s|__CIPI_DEPLOY_PATH__|$dh|g" \
            -e "s|__CIPI_PHP_VERSION__|$v|g" \
            -e "s|__CIPI_REPOSITORY__|$repo_safe|g" \
            -e "s|__CIPI_BRANCH__|$branch_safe|g" \
            -e "s|__CIPI_KEEP_RELEASES__|$(_deploy_cfg_keep_releases "$an")|g" \
            -e "s|__CIPI_BUILD_TIMEOUT__|$(deploy_timeout_get "$an" build)|g" \
            -e "s|__CIPI_STEP_TIMEOUT__|$(deploy_timeout_get "$an" step)|g" \
            -e "s|__CIPI_NODE_VERSION__|$(app_get "$an" node_version)|g" \
            -e "s|__CIPI_NODE_MODE__|$(app_get "$an" node_mode)|g" \
            -e "s|__CIPI_NODE_OUTPUT__|$(app_get "$an" node_output)|g" \
            "$tpl" | app_write "$an" "${dh}/.deployer/deploy.php"
        deployer_audit_ensure_hook "$an" false || warn "Deploy audit hook not added to ${dh}/.deployer/deploy.php"
        deployer_release_name_ensure_hook "$an" || warn "Release numbering guard not added to ${dh}/.deployer/deploy.php"
        declare -f _node_recipe_config_write >/dev/null 2>&1 || source "${CIPI_LIB}/node.sh"
        _node_recipe_config_write "$an"
        return 0
    fi

    # Laravel Rust: releases, cargo build, blue/green switch (lib/deployer/rust.php)
    if [[ "$type" == "rust" ]]; then
        local rust_migrate rust_sched rust_bin
        if [[ "$(_deploy_cfg_bool "$an" deploy_migrate true)" == "true" ]]; then
            rust_migrate="'rust:migrate',"
        else
            rust_migrate="// migrations disabled (cipi app deploy-config $an --migrate)"
        fi
        if [[ "$(app_get "$an" rust_scheduler)" == "true" ]]; then
            rust_sched="after('deploy:symlink', 'rust:scheduler');"
        else
            rust_sched="// scheduler off (cipi app edit $an --scheduler=on)"
        fi
        rust_bin=$(app_get "$an" rust_bin)
        [[ "$rust_bin" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}$ ]] || rust_bin=""
        local rust_ssr=false
        [[ "$(app_get "$an" rust_ssr)" == "true" ]] && rust_ssr=true
        sed -e "s|__CIPI_APP_USER__|$an|g" \
            -e "s|__CIPI_DEPLOY_PATH__|$dh|g" \
            -e "s|__CIPI_PHP_VERSION__|$v|g" \
            -e "s|__CIPI_REPOSITORY__|$repo_safe|g" \
            -e "s|__CIPI_BRANCH__|$branch_safe|g" \
            -e "s|__CIPI_KEEP_RELEASES__|$(_deploy_cfg_keep_releases "$an")|g" \
            -e "s|__CIPI_BUILD_TIMEOUT__|$(deploy_timeout_get "$an" build)|g" \
            -e "s|__CIPI_STEP_TIMEOUT__|$(deploy_timeout_get "$an" step)|g" \
            -e "s|__CIPI_NODE_VERSION__|$(app_get "$an" node_version)|g" \
            -e "s|__CIPI_RUST_BIN__|$rust_bin|g" \
            -e "s|__CIPI_RUST_SSR__|$rust_ssr|g" \
            -e "s|__CIPI_RUST_MIGRATE__|$rust_migrate|g" \
            -e "s|__CIPI_RUST_SCHEDULER__|$rust_sched|g" \
            "$tpl" | app_write "$an" "${dh}/.deployer/deploy.php"
        deployer_audit_ensure_hook "$an" false || warn "Deploy audit hook not added to ${dh}/.deployer/deploy.php"
        deployer_release_name_ensure_hook "$an" || warn "Release numbering guard not added to ${dh}/.deployer/deploy.php"
        _deployer_shared_hook "$an"
        declare -f _node_recipe_config_write >/dev/null 2>&1 || source "${CIPI_LIB}/node.sh"
        _node_recipe_config_write "$an"
        return 0
    fi

    # Laravel Go: releases, go build, blue/green switch (lib/deployer/go.php)
    if [[ "$type" == "go" ]]; then
        local go_migrate go_sched go_ssr=false
        if [[ "$(_deploy_cfg_bool "$an" deploy_migrate true)" == "true" ]]; then
            go_migrate="'go:migrate',"
        else
            go_migrate="// migrations disabled (cipi app deploy-config $an --migrate)"
        fi
        if [[ "$(app_get "$an" go_scheduler)" == "true" ]]; then
            go_sched="after('deploy:symlink', 'go:scheduler');"
        else
            go_sched="// scheduler off (cipi app edit $an --scheduler=on)"
        fi
        [[ "$(app_get "$an" go_ssr)" == "true" ]] && go_ssr=true
        # The main package: the repository's root, or the directory of
        # cipi app edit <app> --go-main=./cmd/server.
        local go_main; go_main=$(app_get "$an" go_main)
        [[ "$go_main" =~ ^\./[A-Za-z0-9_][A-Za-z0-9_./-]{0,127}$ && "$go_main" != *..* && "$go_main" != *//* ]] || go_main="."
        sed -e "s|__CIPI_APP_USER__|$an|g" \
            -e "s|__CIPI_DEPLOY_PATH__|$dh|g" \
            -e "s|__CIPI_PHP_VERSION__|$v|g" \
            -e "s|__CIPI_REPOSITORY__|$repo_safe|g" \
            -e "s|__CIPI_BRANCH__|$branch_safe|g" \
            -e "s|__CIPI_KEEP_RELEASES__|$(_deploy_cfg_keep_releases "$an")|g" \
            -e "s|__CIPI_BUILD_TIMEOUT__|$(deploy_timeout_get "$an" build)|g" \
            -e "s|__CIPI_STEP_TIMEOUT__|$(deploy_timeout_get "$an" step)|g" \
            -e "s|__CIPI_NODE_VERSION__|$(app_get "$an" node_version)|g" \
            -e "s|__CIPI_GO_SSR__|$go_ssr|g" \
            -e "s|__CIPI_GO_MAIN__|$go_main|g" \
            -e "s|__CIPI_GO_MIGRATE__|$go_migrate|g" \
            -e "s|__CIPI_GO_SCHEDULER__|$go_sched|g" \
            "$tpl" | app_write "$an" "${dh}/.deployer/deploy.php"
        deployer_audit_ensure_hook "$an" false || warn "Deploy audit hook not added to ${dh}/.deployer/deploy.php"
        deployer_release_name_ensure_hook "$an" || warn "Release numbering guard not added to ${dh}/.deployer/deploy.php"
        _deployer_shared_hook "$an"
        declare -f _node_recipe_config_write >/dev/null 2>&1 || source "${CIPI_LIB}/node.sh"
        _node_recipe_config_write "$an"
        return 0
    fi

    # WordPress and Symfony: releases, shared/, the same clocks as Laravel's
    # (lib/deployer/{wordpress,symfony}.php, lib/frameworks.sh).
    if [[ "$type" == "wordpress" || "$type" == "symfony" ]]; then
        declare -f fw_shared_dirs >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
        local fw_doc fw_dirs fw_files="[]" fw_migrate fw_core=""
        fw_doc=$(app_get "$an" docroot)
        [[ -n "$fw_doc" || "$type" != symfony ]] || fw_doc="public"
        fw_dirs=$(fw_shared_dirs "$type" "$fw_doc" | jq -R . | jq -s -c .)
        if [[ "$type" == "wordpress" ]]; then
            if fw_wp_reads_dotenv "$fw_doc"; then fw_files="['.env']"; else fw_files="['wp-config.php']"; fi
            fw_core=$(fw_wp_core_dir "$fw_doc")
        fi
        # Composer's credentials (cipi auth create), as for a Laravel app.
        if [[ -f "${dh}/shared/auth.json" ]]; then
            if [[ "$fw_files" == "[]" ]]; then fw_files="['auth.json']"; else fw_files="${fw_files%]}, 'auth.json']"; fi
        fi
        fw_dirs="${fw_dirs//\"/\'}"
        if [[ "$(_deploy_cfg_bool "$an" deploy_migrate true)" == "true" ]]; then
            fw_migrate="'symfony:migrate',"
        else
            fw_migrate="// doctrine migrations disabled (deploy-config)"
        fi
        sed -e "s|__CIPI_APP_USER__|$an|g" \
            -e "s|__CIPI_DEPLOY_PATH__|$dh|g" \
            -e "s|__CIPI_PHP_VERSION__|$v|g" \
            -e "s|__CIPI_REPOSITORY__|$repo_safe|g" \
            -e "s|__CIPI_BRANCH__|$branch_safe|g" \
            -e "s|__CIPI_KEEP_RELEASES__|$(_deploy_cfg_keep_releases "$an")|g" \
            -e "s|__CIPI_BUILD_TIMEOUT__|$(deploy_timeout_get "$an" build)|g" \
            -e "s|__CIPI_STEP_TIMEOUT__|$(deploy_timeout_get "$an" step)|g" \
            -e "s|__CIPI_DOCROOT__|$fw_doc|g" \
            -e "s|__CIPI_WP_CORE__|$fw_core|g" \
            -e "s|__CIPI_SHARED_FILES__|$fw_files|g" \
            -e "s|__CIPI_SHARED_DIRS__|$fw_dirs|g" \
            -e "s|__CIPI_SYMFONY_MIGRATE__|$fw_migrate|g" \
            "$tpl" | app_write "$an" "${dh}/.deployer/deploy.php"
        deployer_audit_ensure_hook "$an" false || warn "Deploy audit hook not added to ${dh}/.deployer/deploy.php"
        deployer_release_name_ensure_hook "$an" || warn "Release numbering guard not added to ${dh}/.deployer/deploy.php"
        _deployer_shared_hook "$an"
        return 0
    fi

    # Custom apps: classic template has no recipe hooks / keep_releases placeholders
    if [[ "$type" == "custom" ]]; then
        sed -e "s|__CIPI_APP_USER__|$an|g" \
            -e "s|__CIPI_DEPLOY_PATH__|$dh|g" \
            -e "s|__CIPI_PHP_VERSION__|$v|g" \
            -e "s|__CIPI_REPOSITORY__|$repo_safe|g" \
            -e "s|__CIPI_BRANCH__|$branch_safe|g" \
            "$tpl" | app_write "$an" "${dh}/.deployer/deploy.php"
        deployer_audit_ensure_hook "$an" true || warn "Deploy audit hook not added to ${dh}/.deployer/deploy.php"
        return 0
    fi

    local kr shared_files
    kr=$(_deploy_cfg_keep_releases "$an")
    if [[ -f "${dh}/shared/auth.json" ]]; then
        shared_files="['.env', 'auth.json']"
    else
        shared_files="['.env']"
    fi

    local h_storage h_migrate h_optimize h_horizon h_queue h_extra
    [[ "$(_deploy_cfg_bool "$an" deploy_storage_link true)" == "true" ]] \
        && h_storage="after('deploy:vendors', 'artisan:storage:link');" \
        || h_storage="// artisan:storage:link disabled (deploy-config)"
    [[ "$(_deploy_cfg_bool "$an" deploy_migrate true)" == "true" ]] \
        && h_migrate="after('deploy:vendors', 'artisan:migrate');" \
        || h_migrate="// artisan:migrate disabled (deploy-config)"
    [[ "$(_deploy_cfg_bool "$an" deploy_optimize true)" == "true" ]] \
        && h_optimize="after('deploy:vendors', 'artisan:optimize');" \
        || h_optimize="// artisan:optimize disabled (deploy-config)"
    [[ "$(_deploy_cfg_bool "$an" deploy_horizon_terminate true)" == "true" ]] \
        && h_horizon="before('deploy:symlink', 'horizon:terminate');" \
        || h_horizon="// horizon:terminate disabled (deploy-config)"
    [[ "$(_deploy_cfg_bool "$an" deploy_queue_restart true)" == "true" ]] \
        && h_queue="after('deploy:symlink', 'artisan:queue:restart');" \
        || h_queue="// artisan:queue:restart disabled (deploy-config)"

    local extra_body extra_task
    extra_body=$(_deploy_cfg_extra_artisan_body "$an")
    if [[ -n "$extra_body" ]]; then
        h_extra="after('deploy:vendors', 'cipi:extra_artisan');"
        extra_task=$(printf "task('cipi:extra_artisan', function () {\n%s});\n" "$extra_body")
    else
        h_extra="// no extra artisan (deploy-config)"
        extra_task=""
    fi

    # Write template with line-based placeholders; inject multiline extra-artisan task if any
    local tmp line
    tmp=$(mktemp)
    sed -e "s|__CIPI_APP_USER__|$an|g" \
        -e "s|__CIPI_DEPLOY_PATH__|$dh|g" \
        -e "s|__CIPI_PHP_VERSION__|$v|g" \
        -e "s|__CIPI_REPOSITORY__|$repo_safe|g" \
        -e "s|__CIPI_BRANCH__|$branch_safe|g" \
        -e "s|__CIPI_KEEP_RELEASES__|$kr|g" \
        -e "s|__CIPI_BUILD_TIMEOUT__|$(deploy_timeout_get "$an" build)|g" \
        -e "s|__CIPI_STEP_TIMEOUT__|$(deploy_timeout_get "$an" step)|g" \
        -e "s|__CIPI_SHARED_FILES__|$shared_files|g" \
        -e "s|__CIPI_HOOK_STORAGE_LINK__|$h_storage|g" \
        -e "s|__CIPI_HOOK_MIGRATE__|$h_migrate|g" \
        -e "s|__CIPI_HOOK_OPTIMIZE__|$h_optimize|g" \
        -e "s|__CIPI_HOOK_HORIZON_TERMINATE__|$h_horizon|g" \
        -e "s|__CIPI_HOOK_QUEUE_RESTART__|$h_queue|g" \
        -e "s|__CIPI_HOOK_EXTRA_ARTISAN__|$h_extra|g" \
        "$tpl" > "$tmp"

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == *"__CIPI_EXTRA_ARTISAN_TASK__"* ]]; then
            # An `if`, not `[[ … ]] && …`: the placeholder is the template's
            # last line, and the loop is now one side of a pipeline — its
            # status counts (pipefail, set -e).
            if [[ -n "$extra_task" ]]; then printf '%s' "$extra_task"; fi
        else
            printf '%s\n' "$line"
        fi
    done < "$tmp" | app_write "$an" "${dh}/.deployer/deploy.php" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    deployer_audit_ensure_hook "$an" false || warn "Deploy audit hook not added to ${dh}/.deployer/deploy.php"
    deployer_release_name_ensure_hook "$an" || warn "Release numbering guard not added to ${dh}/.deployer/deploy.php"
    _deployer_shared_hook "$an"
    # The recipe just written has the three hooks: the flow always goes with it.
    deployer_flow_ensure_hook "$an" || warn "Deploy flow not added to ${dh}/.deployer/deploy.php — storage:link, optimize and migrate run twice"
}

# Recreate deploy.php for an existing app (detects type from apps.json)
_create_deployer_config_for_app() {
    local app="$1"
    local repo branch php_ver type
    repo=$(app_get "$app" repository)
    branch=$(app_get "$app" branch)
    php_ver=$(app_get "$app" php)
    if [[ "$(app_get "$app" node_framework)" == "laravel-rust" ]]; then type="rust"
    elif [[ "$(app_get "$app" node_framework)" == "laravel-go" ]]; then type="go"
    elif [[ "$(app_get "$app" runtime)" == "node" ]]; then type="node"
    elif [[ -n "$(app_framework "$app")" ]]; then type="$(app_framework "$app")"
    elif [[ "$(app_get "$app" custom)" == "true" ]]; then type="custom"
    elif [[ -n "$(app_get "$app" octane)" ]]; then type="laravel-octane"
    else type="laravel"
    fi
    _create_deployer_config_from_template "$type" "$app" "$repo" "${branch:-main}" "$php_ver"
    _sync_node_build_script "$app"
}

# Show / edit structured deploy recipe options (apps.json → regenerate deploy.php).
# Usage:
#   cipi app deploy-config <app> [--json]
#   cipi app deploy-config <app> --keep-releases=5 --no-migrate --extra-artisan=view:clear,db:seed
#   cipi app deploy-config <app> --build-timeout=2700 --step-timeout=600
#
# A Node app (a custom app with a release recipe) takes what is not an artisan
# hook: --keep-releases, --build-timeout, --step-timeout, --predeploy-snapshot.
app_deploy_config() {
    local app="${1:-}"; shift || true
    [[ -z "$app" ]] && {
        error "Usage: cipi app deploy-config <app> [--json] [--keep-releases=N] [--migrate|--no-migrate] ..."
        exit 1
    }
    app_exists "$app" || { error "Not found"; exit 1; }
    local is_custom is_node=false is_binary=false bin_kind="" bin_label="" fw; is_custom=$(app_get "$app" custom)
    [[ "$(app_get "$app" runtime)" == "node" ]] && is_node=true
    # Laravel Rust: a Node-family app whose recipe also runs migrations. Laravel
    # Go the same — what follows is for the two, each under its own name.
    bin_kind=$(app_binary_kind "$app")
    if [[ -n "$bin_kind" ]]; then is_binary=true; bin_label=$(binary_label "$bin_kind"); fi
    fw=$(app_framework "$app")
    [[ "$is_custom" == "true" && "$is_node" != true && -z "$fw" ]] && { error "Custom apps have no zero-downtime deploy.php recipe"; exit 1; }

    unset ARG_json ARG_keep_releases ARG_build_timeout ARG_step_timeout ARG_migrate ARG_no_migrate ARG_optimize ARG_no_optimize \
        ARG_storage_link ARG_no_storage_link ARG_queue_restart ARG_no_queue_restart \
        ARG_horizon_terminate ARG_no_horizon_terminate ARG_extra_artisan ARG_clear_extra_artisan \
        ARG_node_build ARG_no_node_build ARG_predeploy_snapshot ARG_no_predeploy_snapshot 2>/dev/null || true

    parse_args "$@"
    local want_json=false
    [[ "${ARG_json:-}" == "true" ]] && want_json=true

    local editing=false
    [[ -n "${ARG_keep_releases+x}" || -n "${ARG_build_timeout+x}" || -n "${ARG_step_timeout+x}" \
        || -n "${ARG_migrate+x}" || -n "${ARG_no_migrate+x}" \
        || -n "${ARG_optimize+x}" || -n "${ARG_no_optimize+x}" \
        || -n "${ARG_storage_link+x}" || -n "${ARG_no_storage_link+x}" \
        || -n "${ARG_queue_restart+x}" || -n "${ARG_no_queue_restart+x}" \
        || -n "${ARG_horizon_terminate+x}" || -n "${ARG_no_horizon_terminate+x}" \
        || -n "${ARG_extra_artisan+x}" || -n "${ARG_clear_extra_artisan+x}" \
        || -n "${ARG_node_build+x}" || -n "${ARG_no_node_build+x}" \
        || -n "${ARG_predeploy_snapshot+x}" || -n "${ARG_no_predeploy_snapshot+x}" ]] && editing=true

    if [[ "$editing" == "true" ]]; then
        # Checked before anything is written: a number that is refused leaves the app as it was.
        # WordPress and Symfony: no artisan. Symfony's migrate is Doctrine's.
        if [[ -n "$fw" && -n "${ARG_optimize+x}${ARG_no_optimize+x}${ARG_storage_link+x}${ARG_no_storage_link+x}${ARG_queue_restart+x}${ARG_no_queue_restart+x}${ARG_horizon_terminate+x}${ARG_no_horizon_terminate+x}${ARG_extra_artisan+x}${ARG_clear_extra_artisan+x}" ]]; then
            error "'${app}' is a $(declare -f fw_label >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"; fw_label "$fw") app: its recipe has no artisan hooks."
            echo "  It takes --keep-releases, --build-timeout, --step-timeout, --predeploy-snapshot and --node-build$([[ "$fw" == symfony ]] && echo ", --migrate|--no-migrate (Doctrine)")."
            exit 1
        fi
        if [[ "$fw" == wordpress && -n "${ARG_migrate+x}${ARG_no_migrate+x}" ]]; then
            error "'${app}' is a WordPress app: there are no migrations to turn on or off."
            exit 1
        fi
        if [[ "$is_binary" == true && -n "${ARG_optimize+x}${ARG_no_optimize+x}${ARG_storage_link+x}${ARG_no_storage_link+x}${ARG_queue_restart+x}${ARG_no_queue_restart+x}${ARG_horizon_terminate+x}${ARG_no_horizon_terminate+x}${ARG_extra_artisan+x}${ARG_clear_extra_artisan+x}${ARG_node_build+x}${ARG_no_node_build+x}" ]]; then
            error "'${app}' is a ${bin_label} app: its recipe has no artisan hooks. It takes --keep-releases, --build-timeout, --step-timeout, --predeploy-snapshot and --migrate|--no-migrate."
            echo "  Its frontend build: cipi app edit ${app} --build=\"…\"   Worker and scheduler: cipi app edit ${app} --queue=on|off --scheduler=on|off"
            exit 1
        fi
        if [[ "$is_node" == true && "$is_binary" != true && -n "${ARG_migrate+x}${ARG_no_migrate+x}${ARG_optimize+x}${ARG_no_optimize+x}${ARG_storage_link+x}${ARG_no_storage_link+x}${ARG_queue_restart+x}${ARG_no_queue_restart+x}${ARG_horizon_terminate+x}${ARG_no_horizon_terminate+x}${ARG_extra_artisan+x}${ARG_clear_extra_artisan+x}${ARG_node_build+x}${ARG_no_node_build+x}" ]]; then
            error "'${app}' is a Node app: its recipe has no artisan hooks. It takes --keep-releases, --build-timeout, --step-timeout and --predeploy-snapshot."
            echo "  Its build command: cipi app edit ${app} --build=\"…\""
            exit 1
        fi
        if [[ -n "${ARG_keep_releases+x}" ]]; then
            [[ "${ARG_keep_releases}" =~ ^[0-9]+$ ]] && (( ARG_keep_releases >= 1 && ARG_keep_releases <= 20 )) \
                || { error "keep-releases must be an integer 1–20"; exit 1; }
        fi
        local tk tv tdef tmin tmax
        for tk in build step; do
            tv="ARG_${tk}_timeout"
            [[ -n "${!tv+x}" ]] || continue
            read -r tdef tmin tmax <<< "$(deploy_timeout_bounds "$tk")"
            deploy_timeout_valid "$tk" "${!tv}" \
                || { error "--${tk}-timeout is a number of seconds from ${tmin} to ${tmax} (${tdef} unless set)"; exit 1; }
        done
        [[ -n "${ARG_keep_releases+x}" ]] && app_set "$app" keep_releases "${ARG_keep_releases}"
        [[ -n "${ARG_build_timeout+x}" ]] && deploy_timeout_set "$app" build "${ARG_build_timeout}"
        [[ -n "${ARG_step_timeout+x}" ]] && deploy_timeout_set "$app" step "${ARG_step_timeout}"
        [[ "${ARG_migrate:-}" == "true" ]] && app_unset "$app" deploy_migrate
        [[ "${ARG_no_migrate:-}" == "true" ]] && app_set "$app" deploy_migrate "false"
        [[ "${ARG_optimize:-}" == "true" ]] && app_unset "$app" deploy_optimize
        [[ "${ARG_no_optimize:-}" == "true" ]] && app_set "$app" deploy_optimize "false"
        [[ "${ARG_storage_link:-}" == "true" ]] && app_unset "$app" deploy_storage_link
        [[ "${ARG_no_storage_link:-}" == "true" ]] && app_set "$app" deploy_storage_link "false"
        [[ "${ARG_queue_restart:-}" == "true" ]] && app_unset "$app" deploy_queue_restart
        [[ "${ARG_no_queue_restart:-}" == "true" ]] && app_set "$app" deploy_queue_restart "false"
        [[ "${ARG_horizon_terminate:-}" == "true" ]] && app_unset "$app" deploy_horizon_terminate
        [[ "${ARG_no_horizon_terminate:-}" == "true" ]] && app_set "$app" deploy_horizon_terminate "false"

        if [[ "${ARG_clear_extra_artisan:-}" == "true" ]]; then
            app_unset "$app" extra_artisan
        elif [[ -n "${ARG_extra_artisan+x}" ]]; then
            local -a arts=()
            local part
            IFS=',' read -ra arts <<< "${ARG_extra_artisan}"
            local -a clean=()
            for part in "${arts[@]}"; do
                part="${part#"${part%%[![:space:]]*}"}"
                part="${part%"${part##*[![:space:]]}"}"
                [[ -z "$part" ]] && continue
                _deploy_cfg_valid_artisan "$part" || { error "Invalid extra artisan: ${part}"; exit 1; }
                clean+=("$part")
            done
            if [[ ${#clean[@]} -eq 0 ]]; then
                app_unset "$app" extra_artisan
            else
                app_set_json "$app" extra_artisan "$(printf '%s\n' "${clean[@]}" | jq -R . | jq -s -c .)"
            fi
        fi

        if [[ -n "${ARG_node_build+x}" || "${ARG_no_node_build:-}" == "true" ]]; then
            if [[ "${ARG_no_node_build:-}" == "true" || -z "${ARG_node_build:-}" ]]; then
                app_unset "$app" node_build
                _sync_node_build_script "$app"
            else
                _validate_node_build_cmd "${ARG_node_build}" || {
                    error "Invalid --node-build command"
                    exit 1
                }
                app_set "$app" node_build "${ARG_node_build}"
                _sync_node_build_script "$app"
            fi
        fi
        [[ "${ARG_predeploy_snapshot:-}" == "true" ]] && app_set "$app" predeploy_snapshot "true"
        [[ "${ARG_no_predeploy_snapshot:-}" == "true" ]] && app_unset "$app" predeploy_snapshot

        _create_deployer_config_for_app "$app"
        log_action "DEPLOY-CONFIG UPDATED: $app"
        success "Deploy config updated for ${app} (deploy.php regenerated)"
    fi

    # Show (always, or after edit)
    local kr nb snap extra b_mig b_opt b_sl b_qr b_ht t_build t_step
    kr=$(_deploy_cfg_keep_releases "$app")
    t_build=$(deploy_timeout_get "$app" build)
    t_step=$(deploy_timeout_get "$app" step)
    if [[ "$is_binary" == true ]]; then
        snap=$(_deploy_cfg_bool "$app" predeploy_snapshot false)
        b_mig=$(_deploy_cfg_bool "$app" deploy_migrate true)
        if [[ "$want_json" == "true" ]]; then
            jq -n --arg app "$app" --argjson keep_releases "$kr" --argjson predeploy_snapshot "$snap" \
                --argjson migrate "$b_mig" --argjson build_timeout "$t_build" --argjson step_timeout "$t_step" \
                --arg framework "$(app_get "$app" node_framework)" \
                '{app: $app, runtime: "node", framework: $framework, keep_releases: $keep_releases,
                  migrate: $migrate, predeploy_snapshot: $predeploy_snapshot,
                  build_timeout: $build_timeout, step_timeout: $step_timeout}'
            return 0
        fi
        echo -e "\n${BOLD}Deploy config — ${app}${NC} ${DIM}(${bin_label} app)${NC}"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        printf "  %-20s %s\n" "keep_releases" "$kr"
        printf "  %-20s %s\n" "migrate" "${b_mig}  (bin/app migrate --force, before the switch)"
        printf "  %-20s %s\n" "predeploy_snapshot" "$snap"
        printf "  %-20s %s\n" "build_timeout" "${t_build}s  (packages, frontend build and $([[ "$bin_kind" == go ]] && echo "go build" || echo "cargo build"), each)"
        printf "  %-20s %s\n" "step_timeout" "${t_step}s  (every other command)"
        echo -e "  ${DIM}Frontend build, worker, scheduler: cipi app edit ${app} --build=… --queue=on|off --scheduler=on|off${NC}"
        echo ""
        return 0
    fi
    if [[ "$is_node" == true ]]; then
        snap=$(_deploy_cfg_bool "$app" predeploy_snapshot false)
        if [[ "$want_json" == "true" ]]; then
            jq -n --arg app "$app" --argjson keep_releases "$kr" --argjson predeploy_snapshot "$snap" \
                --argjson build_timeout "$t_build" --argjson step_timeout "$t_step" \
                '{app: $app, runtime: "node", keep_releases: $keep_releases, predeploy_snapshot: $predeploy_snapshot,
                  build_timeout: $build_timeout, step_timeout: $step_timeout}'
            return 0
        fi
        echo -e "\n${BOLD}Deploy config — ${app}${NC} ${DIM}(Node app)${NC}"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        printf "  %-20s %s\n" "keep_releases" "$kr"
        printf "  %-20s %s\n" "predeploy_snapshot" "$snap"
        printf "  %-20s %s\n" "build_timeout" "${t_build}s  (install and build, each)"
        printf "  %-20s %s\n" "step_timeout" "${t_step}s  (every other command)"
        echo -e "  ${DIM}Build command, start command, output: cipi app edit ${app} --build=… --start=… --output=…${NC}"
        echo ""
        return 0
    fi
    if [[ -n "$fw" ]]; then
        nb=$(app_get "$app" node_build)
        snap=$(_deploy_cfg_bool "$app" predeploy_snapshot false)
        b_mig=$(_deploy_cfg_bool "$app" deploy_migrate true)
        if [[ "$want_json" == "true" ]]; then
            jq -n --arg app "$app" --arg fw "$fw" --argjson keep_releases "$kr" --argjson predeploy_snapshot "$snap" \
                --argjson migrate "$b_mig" --arg node_build "${nb:-}" \
                --argjson build_timeout "$t_build" --argjson step_timeout "$t_step" \
                '{app: $app, framework: $fw, keep_releases: $keep_releases, predeploy_snapshot: $predeploy_snapshot,
                  node_build: (if $node_build == "" then null else $node_build end),
                  build_timeout: $build_timeout, step_timeout: $step_timeout}
                 + (if $fw == "symfony" then {migrate: $migrate} else {} end)'
            return 0
        fi
        declare -f fw_label >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
        echo -e "\n${BOLD}Deploy config — ${app}${NC} ${DIM}($(fw_label "$fw") app)${NC}"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        printf "  %-20s %s\n" "keep_releases" "$kr"
        [[ "$fw" == symfony ]] && printf "  %-20s %s\n" "migrate" "${b_mig}  (Doctrine, when the bundle is installed)"
        printf "  %-20s %s\n" "predeploy_snapshot" "$snap"
        printf "  %-20s %s\n" "node_build" "${nb:-(none)}"
        printf "  %-20s %s\n" "build_timeout" "${t_build}s  (the frontend build)"
        printf "  %-20s %s\n" "step_timeout" "${t_step}s  (every other command)"
        echo ""
        return 0
    fi
    nb=$(app_get "$app" node_build)
    snap=$(_deploy_cfg_bool "$app" predeploy_snapshot false)
    b_mig=$(_deploy_cfg_bool "$app" deploy_migrate true)
    b_opt=$(_deploy_cfg_bool "$app" deploy_optimize true)
    b_sl=$(_deploy_cfg_bool "$app" deploy_storage_link true)
    b_qr=$(_deploy_cfg_bool "$app" deploy_queue_restart true)
    b_ht=$(_deploy_cfg_bool "$app" deploy_horizon_terminate true)
    extra=$(vault_read apps.json | jq -c --arg a "$app" '.[$a].extra_artisan // []')

    if [[ "$want_json" == "true" ]]; then
        jq -n \
            --arg app "$app" \
            --argjson keep_releases "$kr" \
            --argjson migrate "$b_mig" \
            --argjson optimize "$b_opt" \
            --argjson storage_link "$b_sl" \
            --argjson queue_restart "$b_qr" \
            --argjson horizon_terminate "$b_ht" \
            --argjson predeploy_snapshot "$snap" \
            --arg node_build "${nb:-}" \
            --argjson extra_artisan "$extra" \
            --argjson build_timeout "$t_build" \
            --argjson step_timeout "$t_step" \
            '{
                app: $app,
                keep_releases: $keep_releases,
                migrate: $migrate,
                optimize: $optimize,
                storage_link: $storage_link,
                queue_restart: $queue_restart,
                horizon_terminate: $horizon_terminate,
                predeploy_snapshot: $predeploy_snapshot,
                node_build: (if $node_build == "" then null else $node_build end),
                extra_artisan: $extra_artisan,
                build_timeout: $build_timeout,
                step_timeout: $step_timeout
            }'
        return 0
    fi

    echo -e "\n${BOLD}Deploy config — ${app}${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    printf "  %-20s %s\n" "keep_releases" "$kr"
    printf "  %-20s %s\n" "migrate" "$b_mig"
    printf "  %-20s %s\n" "optimize" "$b_opt"
    printf "  %-20s %s\n" "storage_link" "$b_sl"
    printf "  %-20s %s\n" "queue_restart" "$b_qr"
    printf "  %-20s %s\n" "horizon_terminate" "$b_ht"
    printf "  %-20s %s\n" "predeploy_snapshot" "$snap"
    printf "  %-20s %s\n" "node_build" "${nb:-(none)}"
    printf "  %-20s %s\n" "extra_artisan" "$extra"
    printf "  %-20s %s\n" "build_timeout" "${t_build}s  (the frontend build)"
    printf "  %-20s %s\n" "step_timeout" "${t_step}s  (every other command)"
    echo ""
}

# ── AUTH ──────────────────────────────────────────────────────

# shared/auth.json in the recipe's shared_files, on and off: that list is what
# links it into the release, before Composer runs. Laravel's recipe has
# add('shared_files', ['.env']), WordPress's set(…, ['wp-config.php'] or
# ['.env']) and Symfony's an empty one. Only the first was known: on the others
# nothing changed, the answer said it had, and a deploy that needs a private
# package failed with 401 (#681). One line of Cipi's recipes, whatever it lists.
# 0 linked (or already), 1 no such line: a custom app's recipe, or an edited one.
_auth_recipe_line='^\(\(add\|set\)('"'"'shared_files'"'"', \[\)'
_auth_recipe_link() {   # <app>
    local app="$1" f="/home/${1}/.deployer/deploy.php" now
    now=$(app_read "$app" "$f") || return 1
    now=$(grep -m1 "${_auth_recipe_line}.*\]);" <<< "$now") || return 1
    [[ "$now" == *"'auth.json'"* ]] && return 0
    app_sed "$app" "$f" -e "s#${_auth_recipe_line}\]);#\1'auth.json']);#;t" -e "s#${_auth_recipe_line}\(.*\)\]);#\1\3, 'auth.json']);#" || return 1
    now=$(app_read "$app" "$f") || return 1
    grep -q "${_auth_recipe_line}.*'auth.json'\]);" <<< "$now"
}
_auth_recipe_unlink() {   # <app>
    local app="$1" f="/home/${1}/.deployer/deploy.php"
    app_sed "$app" "$f" -e "/${_auth_recipe_line}/{s|, 'auth.json'||;s|'auth.json', ||;s|'auth.json'||}"
}

auth_create() {
    local app="${1:-}"; shift || true
    [[ -z "$app" ]] && { error "Usage: cipi auth create <app> [--force]"; exit 1; }
    parse_args "$@"
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    local auth_file="/home/${app}/shared/auth.json"
    if [[ -f "$auth_file" ]]; then
        if [[ "${ARG_force:-}" != "true" ]] && [[ -t 0 ]]; then
            warn "auth.json already exists for '${app}'"
            confirm "Overwrite?" || { info "Cancelled"; return; }
        elif [[ "${ARG_force:-}" != "true" ]] && [[ ! -t 0 ]]; then
            error "auth.json already exists for '${app}' (pass --force to overwrite)"
            exit 1
        fi
    fi
    # auth.json and deploy.php are the app user's files: written, read and
    # edited as that user (app_as in common.sh), here and in the commands below.
    app_write "$app" "$auth_file" 640 <<JSON
{
    "users": []
}
JSON

    if _auth_recipe_link "$app"; then
        info "auth.json is linked into each release (shared_files, in deploy.php)"
    elif [[ "$(app_get "$app" custom)" == "true" && -z "$(app_framework "$app")" && "$(app_get "$app" runtime)" != "node" ]]; then
        warn "A custom app has no releases for Cipi to link auth.json into: Composer reads ~/.config/composer/auth.json of '${app}', or COMPOSER_AUTH"
    else
        warn "auth.json is not linked into the releases: no shared_files line of Cipi's in /home/${app}/.deployer/deploy.php. Add 'auth.json' to the one it has"
    fi

    log_action "AUTH CREATED: $app"
    cipi_notify \
        "Cipi auth.json created: ${app} on $(hostname)" \
        "Composer auth.json was created.\n\nServer: $(hostname)\nApp: ${app}\nTime: $(notify_now)" \
        auth_create
    success "auth.json created at ${auth_file}"
    # On a terminal the editor opens right away: an auth.json with no
    # credentials in it is of no use, and it took a second command to get
    # there. Not for the panel or a script (no terminal), nor with --no-edit.
    if [[ -t 0 && -t 1 && "${ARG_no_edit:-}" != "true" ]]; then
        auth_edit "$app"
    else
        info "Edit it with: cipi auth edit ${app}"
    fi
}

auth_edit() {
    local app="${1:-}"; shift || true
    [[ -z "$app" ]] && { error "Usage: cipi auth edit <app> [--file=PATH]"; exit 1; }
    parse_args "$@"
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    local auth_file="/home/${app}/shared/auth.json"
    [[ ! -f "$auth_file" ]] && { error "auth.json not found. Run: cipi auth create ${app}"; exit 1; }

    if [[ -n "${ARG_file:-}" ]]; then
        [[ -f "$ARG_file" ]] || { error "File not found: ${ARG_file}"; exit 1; }
        if ! jq empty "$ARG_file" 2>/dev/null; then
            error "Invalid JSON in ${ARG_file}"
            exit 1
        fi
        jq . "$ARG_file" | app_write "$app" "$auth_file" 640
        log_action "AUTH EDITED: $app"
        cipi_notify \
            "Cipi auth.json edited: ${app} on $(hostname)" \
            "Composer auth.json was edited.\n\nServer: $(hostname)\nApp: ${app}\nTime: $(notify_now)" \
            auth_edit
        success "auth.json updated"
        return 0
    fi

    _app_own_check "$app" "$auth_file"
    cipi_editor_pick
    app_as "$app" "${CIPI_EDITOR[@]}" "$auth_file" || { error "${CIPI_EDITOR[0]} exited with an error"; exit 1; }
    if app_read "$app" "$auth_file" | jq empty 2>/dev/null; then
        app_as "$app" chmod 640 "$auth_file" < /dev/null
        log_action "AUTH EDITED: $app"
        cipi_notify \
            "Cipi auth.json edited: ${app} on $(hostname)" \
            "Composer auth.json was edited.\n\nServer: $(hostname)\nApp: ${app}\nTime: $(notify_now)" \
            auth_edit
        success "auth.json updated"
    else
        error "Invalid JSON — file saved but may be malformed. Fix it manually: ${auth_file}"
        exit 1
    fi
}

auth_show() {
    local app="${1:-}"; shift || true
    [[ -z "$app" ]] && { error "Usage: cipi auth show <app> [--json]"; exit 1; }
    parse_args "$@"
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    local auth_file="/home/${app}/shared/auth.json"
    [[ ! -f "$auth_file" ]] && { error "auth.json not found. Run: cipi auth create ${app}"; exit 1; }
    local auth_text=""
    auth_text=$(app_read "$app" "$auth_file") || auth_text=""
    if [[ "${ARG_json:-}" == "true" ]]; then
        jq . <<< "$auth_text"
        return 0
    fi
    echo -e "\n${BOLD}auth.json — ${app}${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    jq . <<< "$auth_text" 2>/dev/null || printf '%s\n' "$auth_text"
    echo ""
}

auth_delete() {
    local app="${1:-}"; shift || true
    [[ -z "$app" ]] && { error "Usage: cipi auth delete <app> [--force]"; exit 1; }
    parse_args "$@"
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    local auth_file="/home/${app}/shared/auth.json"
    [[ ! -f "$auth_file" ]] && { error "auth.json not found for '${app}'"; exit 1; }
    if [[ "${ARG_force:-}" != "true" ]] && [[ -t 0 ]]; then
        confirm "Delete auth.json for '${app}'?" || { info "Cancelled"; return; }
    fi
    app_rm "$app" "$auth_file" || true

    local dp_text=""
    dp_text=$(app_read "$app" "/home/${app}/.deployer/deploy.php") || dp_text=""
    if grep -q "auth.json" <<< "$dp_text"; then
        _auth_recipe_unlink "$app" || true
        info "auth.json removed from Deployer shared_files"
    fi

    log_action "AUTH DELETED: $app"
    cipi_notify \
        "Cipi auth.json deleted: ${app} on $(hostname)" \
        "Composer auth.json was deleted.\n\nServer: $(hostname)\nApp: ${app}\nTime: $(notify_now)" \
        auth_delete
    success "auth.json deleted for '${app}'"
}

# ── BASIC AUTH (HTTP) ─────────────────────────────────────────
# Adds Nginx HTTP Basic Auth (RFC 7617) in front of an app. State lives in
# apps.json ("basic_auth": "true") and the credentials in an htpasswd file at
# /etc/nginx/cipi-basicauth/<app>.htpasswd; _create_nginx_vhost injects the
# auth_basic directives into the location blocks when enabled. NOTE: this is
# the HTTP gatekeeper — unrelated to `cipi auth` (Composer auth.json).

[[ -z "${BASICAUTH_DIR:-}" ]] && readonly BASICAUTH_DIR="/etc/nginx/cipi-basicauth"

_basicauth_file() { echo "${BASICAUTH_DIR}/${1}.htpasswd"; }

# After a vhost regeneration. _create_nginx_vhost already wrote the HTTPS side
# from the app's certificate, so nothing has to be put back: test and reload.
# Status 1 when nginx refuses the configuration (callers revert on it).
_nginx_reapply_ssl() {
    reload_nginx
}

# Add or replace a single user in the app's htpasswd file. Hash via
# `openssl passwd -apr1` (Apache MD5) so apache2-utils/htpasswd isn't required;
# nginx supports apr1 natively.
_basicauth_set_user() {
    local app="$1" user="$2" password="$3"
    local hash; hash=$(openssl passwd -apr1 "$password" 2>/dev/null)
    [[ -z "$hash" ]] && { error "Failed to hash password"; return 1; }
    _basicauth_write_hash "$app" "$user" "$hash"
}

# Write "<user>:<hash>" with an already-computed hash (cipi.yml ships bcrypt or
# SHA-512 crypt hashes — nginx checks them through the system crypt()).
_basicauth_write_hash() {
    local app="$1" user="$2" hash="$3"
    local file; file=$(_basicauth_file "$app")
    [[ "$user" =~ ^[A-Za-z0-9._-]+$ ]] || { error "Invalid basic auth user '${user}'"; return 1; }
    [[ "$hash" =~ ^[A-Za-z0-9./\$=]+$ ]] || { error "Invalid password hash for '${user}'"; return 1; }
    # htpasswd lives under /etc/nginx (same root mount as /etc/cipi). Recover
    # remount-ro before mkdir; fail closed so callers never think auth was set.
    if ! _cipi_ensure_config_writable; then
        error "Cannot write credentials: filesystem is read-only (${BASICAUTH_DIR})"
        [[ -n "${_CIPI_REMOUNT_ERR:-}" ]] && error "Remount failed: ${_CIPI_REMOUNT_ERR}"
        error "Try as root: mount -n -o remount,rw / && cipi basicauth enable ${app}"
        error "If remount fails, check disk health: dmesg | tail -30; findmnt /"
        return 1
    fi
    # Same FS as /etc/cipi usually — remount nginx path if probe still fails.
    if ! _cipi_path_writable "$BASICAUTH_DIR"; then
        _cipi_remount_rw /etc/nginx || _cipi_remount_rw / || true
        if ! _cipi_path_writable "$BASICAUTH_DIR"; then
            error "Cannot write credentials: filesystem is read-only (${BASICAUTH_DIR})"
            [[ -n "${_CIPI_REMOUNT_ERR:-}" ]] && error "Remount failed: ${_CIPI_REMOUNT_ERR}"
            return 1
        fi
    fi
    mkdir -p "$BASICAUTH_DIR" || {
        error "Cannot create ${BASICAUTH_DIR}"
        return 1
    }
    chown root:www-data "$BASICAUTH_DIR" 2>/dev/null || true
    chmod 750 "$BASICAUTH_DIR" 2>/dev/null || true
    # Exact user match: a regex would let "a.b" also drop "axb".
    if [[ -f "$file" ]]; then
        (umask 027; awk -F: -v u="$user" '$1 != u' "$file" > "${file}.tmp") 2>/dev/null && mv -f "${file}.tmp" "$file"
    fi
    echo "${user}:${hash}" >> "$file" || {
        error "Cannot write ${file}"
        return 1
    }
    chown root:www-data "$file" 2>/dev/null || true
    chmod 640 "$file" 2>/dev/null || true
    return 0
}

_basicauth_remove_user() {
    local app="$1" user="$2"
    local file; file=$(_basicauth_file "$app")
    [[ -f "$file" ]] || return 0
    _cipi_ensure_config_writable || { error "Cannot write ${file}: filesystem is read-only"; return 1; }
    (umask 027; awk -F: -v u="$user" '$1 != u' "$file" > "${file}.tmp") && mv -f "${file}.tmp" "$file" || return 1
    chown root:www-data "$file" 2>/dev/null || true
    chmod 640 "$file" 2>/dev/null || true
}

basicauth_enable() {
    local app="${1:-}"; shift || true
    [[ -z "$app" ]] && { error "Usage: cipi basicauth enable <app> [--user=NAME] [--password=PASS]"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    parse_args "$@"

    local user="${ARG_user:-}" password="${ARG_password:-}" generated=false
    if [[ -z "$user" ]]; then
        if [[ -t 0 ]]; then read_input "Username" "admin" user; else user="admin"; fi
    fi
    if [[ ! "$user" =~ ^[A-Za-z0-9._-]+$ ]]; then
        error "Invalid username. Use letters, digits, dot, underscore, hyphen."; exit 1
    fi
    if [[ -z "$password" ]]; then
        if [[ -t 0 ]]; then
            local p1 p2
            echo -e -n "${CYAN}Password (empty = generate)${NC}: "; read -rs p1; echo ""
            if [[ -z "$p1" ]]; then
                password=$(generate_password 24); generated=true
            else
                echo -e -n "${CYAN}Confirm password${NC}: "; read -rs p2; echo ""
                [[ "$p1" != "$p2" ]] && { error "Passwords do not match"; exit 1; }
                password="$p1"
            fi
        else
            password=$(generate_password 24); generated=true
        fi
    fi

    step "Writing credentials..."
    _basicauth_set_user "$app" "$user" "$password" || exit 1
    app_set "$app" basic_auth "true"
    success "User '${user}' added"

    step "Updating Nginx vhost..."
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    _nginx_reapply_ssl "$app"
    success "Basic auth enabled"
    local agent_p; agent_p=$(_basicauth_agent_in_vhost "$app")
    if [[ -n "$agent_p" ]]; then
        info "cipi/agent is installed: /${agent_p}/ stays reachable without basic auth (webhook, health, MCP check their own tokens)."
        info "To protect it too: cipi basicauth agent ${app} protected"
    fi

    log_action "BASICAUTH ENABLED: $app user=$user"
    cipi_notify \
        "Cipi basic auth enabled: ${app} on $(hostname)" \
        "HTTP basic auth was enabled.\n\nServer: $(hostname)\nApp: ${app}\nDomain: $(app_get "$app" domain)\nUser: ${user}\nTime: $(notify_now)" \
        basicauth_enable

    echo ""
    echo -e "  ${BOLD}Basic auth${NC}  ${GREEN}enabled${NC} for ${CYAN}$(app_get "$app" domain)${NC}"
    echo -e "  ${BOLD}User${NC}        ${CYAN}${user}${NC}"
    if [[ "$generated" == true ]]; then
        echo -e "  ${BOLD}Password${NC}    ${CYAN}${password}${NC}"
        echo -e "  ${YELLOW}${BOLD}⚠ SAVE THIS PASSWORD — shown only once${NC}"
    fi
    echo ""
}

basicauth_disable() {
    local app="${1:-}"
    [[ -z "$app" ]] && { error "Usage: cipi basicauth disable <app>"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }

    # Treat the htpasswd file as the source of truth alongside the flag: if an
    # earlier op (app edit / re-sync) reset basic_auth in apps.json without
    # regenerating the vhost, Nginx keeps enforcing the old auth_basic block and
    # the file lingers. Disabling on flag alone would then leave the app stuck
    # protected with no way to turn it off, so also disable when the file exists.
    local file; file=$(_basicauth_file "$app")
    if [[ "$(app_get "$app" basic_auth)" != "true" ]] && [[ ! -f "$file" ]]; then
        info "Basic auth is not enabled for '${app}'"; return
    fi

    app_set "$app" basic_auth "false"
    rm -f "$file"

    step "Updating Nginx vhost..."
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    _nginx_reapply_ssl "$app"
    success "Basic auth disabled for '${app}'"

    log_action "BASICAUTH DISABLED: $app"
    cipi_notify \
        "Cipi basic auth disabled: ${app} on $(hostname)" \
        "HTTP basic auth was disabled.\n\nServer: $(hostname)\nApp: ${app}\nDomain: $(app_get "$app" domain)\nTime: $(notify_now)" \
        basicauth_disable
}

basicauth_status() {
    local app="${1:-}"; shift || true
    [[ -z "$app" || "$app" == --* ]] && { error "Usage: cipi basicauth status <app> [--json]"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    parse_args "$@"
    local enabled; enabled=$(app_get "$app" basic_auth)
    local file; file=$(_basicauth_file "$app")
    # --json: what the panel reads, with nothing to parse out of colours.
    if [[ "${ARG_json:-}" == "true" ]]; then
        local users="[]" prefix mode="public"
        [[ -f "$file" ]] && users=$(cut -d: -f1 "$file" | jq -R . | jq -sc 'map(select(length > 0))')
        prefix=$(_basicauth_agent_in_vhost "$app")
        [[ "$(app_get "$app" basic_auth_agent)" == "protected" ]] && mode="protected"
        jq -n --arg a "$app" --argjson e "$([[ "$enabled" == "true" ]] && echo true || echo false)" \
            --argjson u "$users" --arg m "$mode" --arg p "$prefix" \
            '{app: $a, enabled: $e, users: $u, agent: {mode: $m, public_prefix: (if $p == "" then null else "/" + $p + "/" end)}}'
        return 0
    fi
    echo -e "\n${BOLD}Basic auth — ${app}${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    if [[ "$enabled" == "true" ]]; then
        printf "  %-10s ${GREEN}%s${NC}\n" "Status" "enabled"
    else
        printf "  %-10s ${DIM}%s${NC}\n" "Status" "disabled"
    fi
    if [[ -f "$file" ]]; then
        printf "  %-10s ${CYAN}%s${NC}\n" "Users" "$(cut -d: -f1 "$file" | paste -sd, -)"
    fi
    local agent_p; agent_p=$(_basicauth_agent_in_vhost "$app")
    if [[ -n "$agent_p" ]]; then
        printf "  %-10s %s\n" "Agent" "/${agent_p}/ left out — cipi/agent checks its own tokens"
    elif [[ "$(app_get "$app" basic_auth_agent)" == "protected" ]]; then
        printf "  %-10s %s\n" "Agent" "behind basic auth (cipi basicauth agent ${app} public)"
    fi
    echo ""
}

# ── cipi/agent behind basic auth (5.11.0) ─────────────────────
#
# The agent's routes authenticate themselves (CIPI_WEBHOOK_TOKEN,
# CIPI_HEALTH_TOKEN, CIPI_MCP_TOKEN, CIPI_ANONYMIZER_TOKEN, signed download
# URLs), and the clients that call them — a Git provider's webhook, an MCP
# client, the panel — have no way to add the site's basic auth. So while basic
# auth is on and the live release has cipi/agent, the agent prefix
# (CIPI_ROUTE_PREFIX, default "cipi") is left out of it. Nothing else is:
# /cipi-other or /cipix stay behind basic auth (the location is
# "^~ /<prefix>/", trailing slash included).
#
# apps.json basic_auth_agent: "protected" keeps the agent behind basic auth
# too (cipi basicauth agent <app> protected). Default: public.

# The prefix to leave out, or nothing (exit 1) when there is none: no agent in
# the live release, the app keeps it protected, not a PHP app, or a proxy
# already owns that prefix.
_basicauth_agent_prefix() {
    local app="$1" home="/home/${1}" prefix
    [[ "$(app_get "$app" basic_auth_agent)" == "protected" ]] && return 1
    [[ "$(app_get "$app" custom)" == "true" || "$(app_get "$app" runtime)" == "node" ]] && return 1
    [[ -f "${home}/current/vendor/cipi/agent/composer.json" ]] || return 1
    prefix=$(grep -E '^[[:space:]]*CIPI_ROUTE_PREFIX[[:space:]]*=' "${home}/shared/.env" 2>/dev/null | tail -1 | cut -d= -f2- \
        | tr -d "[:space:]\"'")
    prefix="${prefix#/}"; prefix="${prefix%/}"
    [[ -n "$prefix" ]] || prefix="cipi"
    # Letters, digits, - and _ in /-separated segments only: it goes into the vhost.
    [[ "$prefix" =~ ^[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*$ && ${#prefix} -le 64 ]] || return 1
    if vault_read apps.json 2>/dev/null | jq -e --arg a "$app" --arg p "/${prefix}/" \
        '(.[$a].proxies // []) | any(.prefix == $p)' >/dev/null 2>&1; then
        return 1
    fi
    echo "$prefix"
}

# The location block, or nothing when there is no prefix. fpm: the request is
# handed to the pool as /index.php inside this location (rewrite … break: no
# second location lookup, so the auth_basic of another location never
# applies); REQUEST_URI keeps the original path, which Laravel routes on.
_basicauth_agent_location() {   # <app> <prefix> fpm|octane [port|upstream]
    local app="$1" prefix="$2" kind="$3" port="${4:-}"
    [[ -n "$prefix" ]] || return 0
    # A port is Octane's on localhost; anything else is the name of its
    # upstream (nginx_octane_upstream_name), PHP-FPM behind it.
    [[ "$port" =~ ^[0-9]+$ ]] && port="127.0.0.1:${port}"
    if [[ "$kind" == octane ]]; then
        cat <<EOF
    # cipi-agent-public:/${prefix}/ — cipi/agent authenticates its own routes (cipi basicauth agent ${app})
    location ^~ /${prefix}/ {
        auth_basic off;
        proxy_http_version 1.1;
        proxy_set_header Host \$http_host;
        proxy_set_header Scheme \$scheme;
        proxy_set_header SERVER_PORT \$server_port;
        proxy_set_header REMOTE_ADDR \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_pass http://${port};
        proxy_next_upstream error;
        proxy_read_timeout 300;
    }
EOF
    else
        cat <<EOF
    # cipi-agent-public:/${prefix}/ — cipi/agent authenticates its own routes (cipi basicauth agent ${app})
    location ^~ /${prefix}/ {
        auth_basic off;
        rewrite ^ /index.php break;
        fastcgi_pass unix:/run/php/${app}.sock;
        fastcgi_param SCRIPT_FILENAME \$realpath_root/index.php;
        include fastcgi_params;
        fastcgi_hide_header X-Powered-By;
        fastcgi_read_timeout 300;
    }
EOF
    fi
}

# The prefix the vhost leaves public now (from its marker comment), or nothing.
# Prints the prefix, or nothing — always with status 0: under `set -o
# pipefail` the grep that finds no marker failed the whole assignment
# (`p=$(…)`), and `cipi basicauth status|enable|agent` exited 1 halfway, after
# printing their first lines, on every app whose vhost has no marker. The
# panel took that for an error and showed the raw output (5.11.0–5.12.x).
_basicauth_agent_in_vhost() {
    { grep -o 'cipi-agent-public:/[^ ]*/' "/etc/nginx/sites-available/${1}" 2>/dev/null || true; } \
        | head -1 | sed 's|^cipi-agent-public:/||; s|/$||'
}

# Rewrite the vhost when what it leaves public is not what it should. Run as
# root after every deploy (deploy_post_release_verify): a release can add the
# agent, remove it or change CIPI_ROUTE_PREFIX. Quiet when already in step.
basicauth_agent_sync() {
    local app="$1" want="" have
    have=$(_basicauth_agent_in_vhost "$app")
    [[ "$(app_get "$app" basic_auth)" == "true" || -n "$have" ]] || return 0
    [[ "$(app_get "$app" suspended)" == "true" ]] && return 0
    [[ "$(app_get "$app" basic_auth)" == "true" ]] && want=$(_basicauth_agent_prefix "$app" 2>/dev/null || true)
    [[ "$want" == "$have" ]] && return 0
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)" || return 1
    if reload_nginx >/dev/null 2>&1; then
        if [[ -n "$want" ]]; then
            info "Basic auth: /${want}/ (cipi/agent) is reachable without it — the agent checks its own tokens"
        else
            info "Basic auth: the cipi/agent routes are behind basic auth again"
        fi
        log_action "BASICAUTH AGENT SYNC: ${app} public=${want:-none}"
    fi
    return 0
}

basicauth_agent() {
    local app="${1:-}" mode="${2:-status}"
    [[ -z "$app" ]] && { error "Usage: cipi basicauth agent <app> [public|protected|status]"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    local p
    case "$mode" in
        status)
            p=$(_basicauth_agent_in_vhost "$app")
            if [[ -n "$p" ]]; then
                echo "cipi/agent routes (/${p}/): public — the agent checks its own tokens"
            elif [[ "$(app_get "$app" basic_auth_agent)" == "protected" ]]; then
                echo "cipi/agent routes: behind basic auth (cipi basicauth agent ${app} public to change)"
            else
                echo "cipi/agent routes: nothing left out (basic auth off, or no cipi/agent in the live release)"
            fi ;;
        public|protected)
            if [[ "$mode" == public ]]; then app_unset "$app" basic_auth_agent; else app_set "$app" basic_auth_agent protected; fi
            if [[ "$(app_get "$app" basic_auth)" == "true" ]]; then
                _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
                _nginx_reapply_ssl "$app"
            fi
            log_action "BASICAUTH AGENT: ${app} ${mode}"
            if [[ "$mode" == public ]]; then
                p=$(_basicauth_agent_in_vhost "$app")
                if [[ -n "$p" ]]; then
                    success "cipi/agent routes (/${p}/) left out of basic auth"
                else
                    success "cipi/agent routes will be left out of basic auth when it is on and the live release has cipi/agent"
                fi
            else
                success "cipi/agent routes stay behind basic auth — Git webhooks and MCP clients will get 401"
            fi ;;
        *) error "Usage: cipi basicauth agent <app> [public|protected|status]"; exit 1 ;;
    esac
}

basicauth_command() {
    local sub="${1:-}"; shift || true
    case "$sub" in
        enable)  basicauth_enable "$@" ;;
        disable) basicauth_disable "$@" ;;
        status)  basicauth_status "$@" ;;
        agent)   basicauth_agent "$@" ;;
        *) error "Unknown: $sub"; echo "Use: enable disable status agent"; exit 1 ;;
    esac
}

# ── SUSPEND / UNSUSPEND ───────────────────────────────────────

app_suspend() {
    local app="${1:-}"
    [[ -z "$app" ]] && { error "Usage: cipi app suspend <app>"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }

    if [[ "$(app_get "$app" suspended)" == "true" ]]; then
        info "App '${app}' is already suspended"; return
    fi

    app_set "$app" suspended "true"

    step "Building suspension page..."
    _ensure_suspended_page

    step "Updating Nginx vhost..."
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    _nginx_reapply_ssl "$app"
    success "App '${app}' suspended — serving offline page (HTTP 503)"

    log_action "APP SUSPENDED: $app"
    cipi_notify \
        "Cipi app suspended: ${app} on $(hostname)" \
        "An app was suspended and is now serving the offline page.\n\nServer: $(hostname)\nApp: ${app}\nDomain: $(app_get "$app" domain)\nTime: $(notify_now)" \
        app_suspend

    echo ""
    echo -e "  ${BOLD}Status${NC}  ${YELLOW}suspended${NC} for ${CYAN}$(app_get "$app" domain)${NC}"
    echo -e "  ${DIM}Restore with: cipi app unsuspend ${app}${NC}"
    echo ""
}

app_unsuspend() {
    local app="${1:-}"
    [[ -z "$app" ]] && { error "Usage: cipi app unsuspend <app>"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }

    if [[ "$(app_get "$app" suspended)" != "true" ]]; then
        info "App '${app}' is not suspended"; return
    fi

    app_set "$app" suspended "false"

    step "Restoring Nginx vhost..."
    _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
    _nginx_reapply_ssl "$app"
    success "App '${app}' is back online"

    log_action "APP UNSUSPENDED: $app"
    cipi_notify \
        "Cipi app unsuspended: ${app} on $(hostname)" \
        "An app was unsuspended and is back online.\n\nServer: $(hostname)\nApp: ${app}\nDomain: $(app_get "$app" domain)\nTime: $(notify_now)" \
        app_unsuspend
}

# ── RESET PASSWORDS ───────────────────────────────────────────

app_reset_password() {
    local app="${1:-}"; [[ -z "$app" ]] && { error "Usage: cipi app reset-password <app>"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    id "$app" &>/dev/null || { error "System user '$app' not found"; exit 1; }

    local new_pass
    new_pass=$(generate_password 40)
    echo "${app}:${new_pass}" | chpasswd

    log_action "APP SSH PASSWORD RESET: $app"

    cipi_notify \
        "Cipi app SSH password reset: ${app} on $(hostname)" \
        "The SSH password for app '${app}' was regenerated.\n\nServer: $(hostname)\nApp: ${app}\nTime: $(notify_now)" \
        app_ssh_password_reset

    echo ""
    echo -e "${GREEN}✓${NC} New SSH password for '${app}': ${CYAN}${new_pass}${NC}"
    echo -e "${YELLOW}${BOLD}⚠ SAVE THIS PASSWORD — shown only once${NC}"
    echo ""
}

app_reset_db_password() {
    local app="${1:-}"; [[ -z "$app" ]] && { error "Usage: cipi app reset-db-password <app>"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    local is_custom; is_custom=$(app_get "$app" custom)
    [[ "$is_custom" == "true" ]] && { error "Custom apps have no database"; exit 1; }
    if [[ -n "$(app_get "$app" db_at)" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/app-db.sh"
        error "The database of '${app}' is not on this server: $(app_db_words "$app")"
        [[ "$(app_get "$app" db_at)" == "sqlite" ]] || echo "  Change its password where it is, then DB_PASSWORD in the .env: cipi app env ${app}"
        exit 1
    fi

    # shellcheck source=/dev/null
    source "${CIPI_LIB}/db.sh"
    local eng new_pass
    eng=$(app_get "$app" engine); [[ -z "$eng" ]] && eng="mariadb"
    eng=$(db_require_engine "$eng") || exit 1

    new_pass=$(generate_password 40)
    db_change_user_password "$eng" "$app" "$new_pass" || { error "Password change failed"; exit 1; }

    local env_file="/home/${app}/shared/.env"
    [[ -f "$env_file" ]] || { warn ".env not found"; return; }
    # As the app user (app_as in common.sh).
    app_sed "$app" "$env_file" "s|^DB_PASSWORD=.*|DB_PASSWORD=${new_pass}|"
    app_as "$app" chmod 640 "$env_file" < /dev/null
    info ".env updated with new DB password"

    log_action "APP DB PASSWORD RESET: $app"

    cipi_notify \
        "Cipi app DB password reset: ${app} on $(hostname)" \
        "The database password for app '${app}' was regenerated.\n\nServer: $(hostname)\nApp: ${app}\nTime: $(notify_now)" \
        app_db_password_reset

    echo ""
    echo -e "${GREEN}✓${NC} New DB password for '${app}': ${CYAN}${new_pass}${NC}"
    echo -e "${YELLOW}${BOLD}⚠ SAVE THIS PASSWORD — shown only once${NC}"
    echo ""
}

# ── CONVERT FPM ↔ Octane ──────────────────────────────────────

# Kept for its callers: the regenerated vhost already carries HTTPS.
_reapply_ssl_if_present() {
    app_has_tls "$1" || return 0
    if nginx -t &>/dev/null; then
        systemctl reload nginx 2>/dev/null || true
    fi
}

_env_set_or_add() {
    local _o; if _o=$(app_of_path "${1:-}"); then _app_own_check "$_o" "$1"; app_call "$_o" "_env_set_or_add" _env_set_or_add "$@" < /dev/null; return; fi
    local file="$1" key="$2" val="$3" esc
    [[ -f "$file" ]] || return 0
    if grep -qE "^${key}=" "$file" 2>/dev/null; then
        # The value is data, not part of the sed script: a "|" or an "&" in it
        # (a value copied from another app's .env by `cipi app clone`) used to
        # end the replacement early — "|e" ran what followed as a command.
        esc=$(printf '%s' "$val" | sed 's/[\\&|]/\\&/g')
        sed -i "s|^${key}=.*|${key}=${esc}|" "$file"
    else
        printf '\n%s=%s\n' "$key" "$val" >> "$file"
    fi
}

# Write a group of KEY=VALUE pairs into an .env.
#
# Keys already in the file are updated in place; the ones that are missing are
# appended together under a single comment header, instead of each arriving
# with its own leading blank line the way _env_set_or_add leaves them — which
# turns twelve new Reverb keys into twelve stanzas.
#
# `fill` = true keeps any existing non-empty value: used where Cipi derives a
# value the application may legitimately have set for itself.
_env_apply_group() {
    local _o; if _o=$(app_of_path "${1:-}"); then _app_own_check "$_o" "$1"; app_call "$_o" "_env_apply_group _env_read_key _env_value" _env_apply_group "$@" < /dev/null; return; fi
    local file="$1" fill="$2" header="$3"; shift 3
    [[ -f "$file" ]] || return 0
    local -a missing=()
    local pair key val cur esc
    for pair in "$@"; do
        key="${pair%%=*}"; val="${pair#*=}"
        if grep -qE "^${key}=" "$file" 2>/dev/null; then
            if [[ "$fill" == "true" ]]; then
                cur=$(_env_read_key "$file" "$key" 2>/dev/null || true)
                [[ -n "$cur" ]] && continue
            fi
            # Data, not sed script (see _env_set_or_add): some of these values
            # were read from the app's own .env a moment ago.
            esc=$(printf '%s' "$val" | sed 's/[\\&|]/\\&/g')
            sed -i "s|^${key}=.*|${key}=${esc}|" "$file"
        else
            missing+=("${key}=${val}")
        fi
    done
    [[ ${#missing[@]} -eq 0 ]] && return 0
    {
        printf '\n'
        if [[ -n "$header" ]] && ! grep -qxF "# ${header}" "$file"; then
            printf '# %s\n' "$header"
        fi
        printf '%s\n' "${missing[@]}"
    } >> "$file"
    return 0
}

_env_remove_keys() {
    local _o; if _o=$(app_of_path "${1:-}"); then _app_own_check "$_o" "$1"; app_call "$_o" "_env_remove_keys" _env_remove_keys "$@" < /dev/null; return; fi
    local file="$1"; shift
    [[ -f "$file" ]] || return 0
    local k
    for k in "$@"; do
        sed -i "/^${k}=/d" "$file" 2>/dev/null || true
    done
}

app_convert() {
    local app="${1:-}"; shift || true
    [[ -z "$app" ]] && { error "Usage: cipi app convert <app> --to=octane|fpm"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    parse_args "$@"
    local to="${ARG_to:-}"
    [[ -z "$to" && "${ARG_octane:-}" == "true" ]] && to="octane"
    [[ -z "$to" && "${ARG_no_octane:-}" == "true" ]] && to="fpm"
    [[ -z "$to" ]] && { error "Usage: cipi app convert <app> --to=octane|fpm"; exit 1; }

    [[ "$(app_get "$app" custom)" == "true" ]] && {
        error "Octane convert is only available for Laravel apps (not custom)"
        exit 1
    }

    local php_ver domain cur_octane
    php_ver=$(app_get "$app" php)
    domain=$(app_get "$app" domain)
    cur_octane=$(app_get "$app" octane)
    local envf="/home/${app}/shared/.env"
    local conf="/etc/supervisor/conf.d/${app}.conf"
    [[ -f "$conf" ]] || echo "" > "$conf"

    case "$to" in
        octane|frankenphp)
            if [[ -n "$cur_octane" ]]; then
                info "App '${app}' is already on Octane (${cur_octane})"
                return 0
            fi
            local port
            port=$(_octane_allocate_port) || { error "No free Octane port in 8100–8999"; exit 1; }
            step "Converting '${app}' → Octane (FrankenPHP) :${port}..."
            app_set "$app" octane "frankenphp"
            app_set "$app" octane_port "$port"
            # JIT was checked against PHP-FPM; on FrankenPHP it is turned on
            # again by hand (cipi app jit checks that build).
            _app_jit_drop_on_convert "$app"
            rm -f "/etc/php/${php_ver}/fpm/pool.d/${app}.conf"
            jit_fpm_global_sync "$php_ver" >/dev/null || true
            reload_php_fpm "$php_ver" 2>/dev/null || true
            declare -f fphp_pin_default >/dev/null 2>&1 || source "${CIPI_LIB}/frankenphp.sh"
            fphp_pin_default "$app"
            _supervisor_remove_program "$app" "${app}-octane"
            _create_supervisor_octane "$app" "$php_ver" "$port"
            reload_supervisor
            _ensure_nginx_octane_map
            _create_nginx_vhost "$app" "$domain" "$php_ver"
            reload_nginx || exit 1
            _reapply_ssl_if_present "$app"
            _env_set_or_add "$envf" "OCTANE_SERVER" "frankenphp"
            _env_set_or_add "$envf" "OCTANE_HTTPS" "true"
            _create_deployer_config_for_app "$app"
            _app_webhook_endpoint_again "$app"
            log_action "APP CONVERT: $app → octane port=$port"
            success "Converted to Octane (FrankenPHP) on 127.0.0.1:${port}"
            info "Ensure the app has laravel/octane + octane:install --server=frankenphp, then: cipi deploy ${app}"
            ;;
        fpm|php-fpm|phpfpm)
            if [[ -z "$cur_octane" ]]; then
                info "App '${app}' is already on PHP-FPM"
                return 0
            fi
            step "Converting '${app}' → PHP-FPM..."
            supervisorctl stop "${app}-octane" 2>/dev/null || true
            _supervisor_remove_program "$app" "${app}-octane"
            reload_supervisor
            app_unset "$app" octane
            app_unset "$app" octane_port
            _app_jit_drop_on_convert "$app"
            declare -f fphp_app_unset >/dev/null 2>&1 || source "${CIPI_LIB}/frankenphp.sh"
            fphp_app_unset "$app"
            rm -rf "${OCTANE_APP_INI_ROOT:?}/${app}"
            _create_fpm_pool "$app" "$php_ver"
            reload_php_fpm "$php_ver" || exit 1
            _create_nginx_vhost "$app" "$domain" "$php_ver"
            reload_nginx || exit 1
            _reapply_ssl_if_present "$app"
            _env_remove_keys "$envf" OCTANE_SERVER OCTANE_HTTPS
            _create_deployer_config_for_app "$app"
            _app_webhook_endpoint_again "$app"
            log_action "APP CONVERT: $app → fpm"
            success "Converted to PHP-FPM"
            ;;
        *)
            error "Invalid --to value. Use: octane|fpm"
            exit 1
            ;;
    esac
}

# ── REVERB ────────────────────────────────────────────────────

app_reverb() {
    local sub="${1:-}"; shift || true
    case "$sub" in
        enable)  _app_reverb_enable "$@" ;;
        disable) _app_reverb_disable "$@" ;;
        status)  _app_reverb_status "$@" ;;
        *) error "Usage: cipi app reverb enable|disable|status <app>"
           echo "      enable [--restart-supervisor]  apply the new open-file limit now"; exit 1 ;;
    esac
}

# Write the .env half of a Reverb setup: credentials, the localhost socket the
# supervisor program binds to, and the public host/port/scheme that both the
# PHP broadcaster and the frontend bundle dial.
#
# Credentials are generated once and then left alone. Rotating them would
# disconnect every live client and invalidate a frontend bundle already built
# against the old key, so an existing non-empty value always wins — which also
# means an app that arrived with its own Reverb credentials keeps them.
#
# The public side is derived from what the server actually serves rather than
# assumed: https/443 once a certificate exists, http/80 before that, and a
# concrete host when the app sits on a wildcard domain (no browser can open a
# socket to "*.example.com"). Re-derived after `cipi ssl install` and after a
# domain change, so these values never drift away from nginx.
#
# `--fill` writes only what is missing. The migration uses it so that an app
# whose .env was tuned by hand — a dedicated socket host, a scheme behind an
# upstream proxy — keeps what it had and only gains the keys it lacked.
_reverb_sync_env() {
    local app="$1" fill="false"
    [[ "${2:-}" == "--fill" ]] && fill="true"
    local envf="/home/${app}/shared/.env"
    [[ -f "$envf" ]] || return 0
    local port; port=$(app_get "$app" reverb_port)
    [[ -n "$port" ]] || return 0

    local domain host scheme pub_port
    domain=$(app_get "$app" domain)
    host=$(domain_url_host "$domain")
    scheme="http"; pub_port="80"
    # Any certificate the app is served with: Let's Encrypt's, a Cloudflare
    # Origin CA one, one of the operator's own.
    if app_has_tls "$app"; then
        scheme="https"; pub_port="443"
    fi

    local rid rkey rsecret
    rid=$(_env_read_key "$envf" REVERB_APP_ID 2>/dev/null || true)
    rkey=$(_env_read_key "$envf" REVERB_APP_KEY 2>/dev/null || true)
    rsecret=$(_env_read_key "$envf" REVERB_APP_SECRET 2>/dev/null || true)
    [[ -n "$rid" ]]     || rid=$(( ($(od -An -N4 -tu4 /dev/urandom | tr -d ' ') % 900000) + 100000 ))
    [[ -n "$rkey" ]]    || rkey=$(openssl rand -hex 10)
    [[ -n "$rsecret" ]] || rsecret=$(openssl rand -hex 16)

    local hdr="Laravel Reverb — managed by Cipi (cipi app reverb status ${app})"

    # Where the supervisor program listens. Cipi owns this pair outright — the
    # port is the one it allocated and wrote into the Supervisor program — so
    # it is written even in fill mode.
    _env_apply_group "$envf" false "$hdr" \
        "REVERB_SERVER_HOST=127.0.0.1" \
        "REVERB_SERVER_PORT=${port}"

    _env_apply_group "$envf" "$fill" "$hdr" \
        "BROADCAST_CONNECTION=reverb" \
        "REVERB_APP_ID=${rid}" \
        "REVERB_APP_KEY=${rkey}" \
        "REVERB_APP_SECRET=${rsecret}" \
        "REVERB_HOST=${host}" \
        "REVERB_PORT=${pub_port}" \
        "REVERB_SCHEME=${scheme}" \
        "VITE_REVERB_APP_KEY=${rkey}" \
        "VITE_REVERB_HOST=${host}" \
        "VITE_REVERB_PORT=${pub_port}" \
        "VITE_REVERB_SCHEME=${scheme}"
}

# Raise the file-descriptor ceilings a WebSocket server runs into, and say what
# is still needed. Supervisor picks its new limit up only on a restart — which
# stops every queue worker on the box, so it is the admin's call, not ours.
_reverb_ensure_capacity() {
    local restart="${1:-false}" rc=0
    _ensure_nginx_ws_limits || rc=$?
    case "$rc" in
        2)  # A raised worker_rlimit_nofile only reaches the workers a reload
            # spawns, so the reload is part of applying it.
            systemctl reload nginx 2>/dev/null || true
            info "nginx raised to ${CIPI_WS_NOFILE} open files / ${CIPI_WS_WORKER_CONNECTIONS} connections per worker" ;;
        1)  warn "Could not raise nginx's worker limits — nginx.conf was left unchanged (check: nginx -t)" ;;
    esac
    if _ensure_supervisor_fd_limit; then
        return 0
    fi
    if [[ "$restart" == "true" ]]; then
        step "Restarting Supervisor to apply the new file-descriptor limit..."
        if systemctl restart supervisor 2>/dev/null; then
            success "Supervisor restarted (${CIPI_WS_NOFILE} open files)"
        else
            warn "systemctl restart supervisor failed — check: systemctl status supervisor"
        fi
        return 0
    fi
    echo ""
    warn "Supervisor is still running with the default limit of open files."
    echo -e "  ${DIM}Reverb gets one file descriptor per connected client, so it will stop"
    echo -e "  accepting clients at around a thousand. The new limit (${CIPI_WS_NOFILE}) is"
    echo -e "  configured and applies on the next Supervisor restart, which also"
    echo -e "  restarts every queue worker on this server:${NC}"
    echo -e "      ${CYAN}systemctl restart supervisor${NC}"
    echo -e "  ${DIM}or re-run this command with ${NC}--restart-supervisor${DIM} to do it now.${NC}"
}

_app_reverb_enable() {
    local app="${1:-}"; shift || true
    [[ -z "$app" ]] && { error "Usage: cipi app reverb enable <app> [--restart-supervisor]"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    # A Laravel Rust app has a Reverb server of its own, in its binary; it is
    # run beside the app's slots (cipi-node-switch) instead of by php artisan.
    # A Laravel Go app the same.
    local is_binary=false bin_kind
    bin_kind=$(app_binary_kind "$app")
    [[ -n "$bin_kind" ]] && is_binary=true
    [[ "$is_binary" == false && "$(app_get "$app" custom)" == "true" ]] && { error "Reverb is only for Laravel, Laravel Rust and Laravel Go apps"; exit 1; }
    parse_args "$@"
    local restart="${ARG_restart_supervisor:-false}"

    if [[ -n "$(app_get "$app" reverb)" ]]; then
        info "Reverb already enabled for '${app}' (port $(app_get "$app" reverb_port))"
        # Converge anyway: a certificate or a domain change since the last
        # enable moves REVERB_HOST/PORT/SCHEME, and a missing credential is
        # exactly what stops reverb:start from booting.
        _reverb_sync_env "$app"
        _reverb_ensure_capacity "$restart"
        return 0
    fi
    local port php_ver domain
    port=$(_reverb_allocate_port) || { error "No free Reverb port in 9000–9099"; exit 1; }
    php_ver=$(app_get "$app" php)
    domain=$(app_get "$app" domain)
    step "Enabling Reverb for '${app}' :${port}..."

    # Remember what the app was broadcasting through, so disabling Reverb puts
    # it back instead of leaving BROADCAST_CONNECTION pointed at a dead server.
    local envf="/home/${app}/shared/.env" prev_broadcast=""
    if [[ -f "$envf" ]]; then
        prev_broadcast=$(_env_read_key "$envf" BROADCAST_CONNECTION 2>/dev/null || true)
    fi
    if [[ -n "$prev_broadcast" && "$prev_broadcast" != "reverb" ]]; then
        app_set "$app" reverb_prev_broadcast "$prev_broadcast"
    fi

    app_set "$app" reverb "true"
    app_set "$app" reverb_port "$port"
    if [[ "$is_binary" == true ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/node.sh"
        _node_state_write "$app"
    else
        local conf="/etc/supervisor/conf.d/${app}.conf"
        [[ -f "$conf" ]] || echo "" > "$conf"
        _supervisor_remove_program "$app" "${app}-reverb"
        _create_supervisor_reverb "$app" "$php_ver" "$port"
        reload_supervisor
    fi
    _create_nginx_vhost "$app" "$domain" "$php_ver"
    reload_nginx || exit 1
    _reapply_ssl_if_present "$app"
    _reverb_sync_env "$app"

    log_action "REVERB ENABLE: $app port=$port"
    success "Reverb enabled on 127.0.0.1:${port}"
    echo -e "  ${DIM}nginx proxies ${NC}/app/{key}${DIM} (WebSocket) and ${NC}/apps/{id}/…${DIM} (broadcast API)"
    echo -e "  to it — an app with its own /app or /apps route cannot share the domain.${NC}"
    if domain_is_wildcard "$domain"; then
        warn "'${domain}' is a wildcard: REVERB_HOST was set to $(domain_url_host "$domain")"
        echo -e "  ${DIM}A multi-tenant frontend has to pick its own host at runtime.${NC}"
    fi
    if ! app_has_tls "$app"; then
        echo -e "  ${DIM}No certificate yet, so REVERB_SCHEME is ${NC}http${DIM} on port 80."
        echo -e "  ${CYAN}cipi ssl install ${app}${NC}${DIM} switches it to wss:// automatically.${NC}"
    fi
    _reverb_ensure_capacity "$restart"
    echo ""
    if [[ "$is_binary" == true ]]; then
        warn "Laravel calls this server one for local development: a single process, connections and channels in memory."
        echo -e "  ${DIM}It suits one server with a moderate number of clients; every deploy and restart"
        echo -e "  drops the open connections (Echo reconnects). REVERB_* in the .env can point at"
        echo -e "  any other Reverb server instead.${NC}"
        if [[ "$bin_kind" == "go" ]]; then
            # reverb:start is a command of every Laravel Go binary: nothing to add to the build.
            info "The server starts beside the app with the next deploy — or now: cipi node restart ${app}"
        else
            info "Add the \"reverb\" feature of laravel-rust in Cargo.toml, then: cipi deploy ${app}"
            echo -e "  ${DIM}The server starts beside the app with that deploy (or, for a release that already"
            echo -e "  has the feature: ${NC}cipi node restart ${app}${DIM}).${NC}"
        fi
    else
        info "Require laravel/reverb in the app, then: cipi deploy ${app}"
    fi
}

_app_reverb_disable() {
    local app="${1:-}"
    [[ -z "$app" ]] && { error "Usage: cipi app reverb disable <app>"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    [[ -z "$(app_get "$app" reverb)" ]] && { info "Reverb already disabled for '${app}'"; return 0; }
    local php_ver domain
    php_ver=$(app_get "$app" php)
    domain=$(app_get "$app" domain)
    step "Disabling Reverb for '${app}'..."
    local is_binary=false
    [[ -n "$(app_binary_kind "$app")" ]] && is_binary=true
    supervisorctl stop "${app}-reverb" 2>/dev/null || true
    if [[ "$is_binary" == false ]]; then
        _supervisor_remove_program "$app" "${app}-reverb"
        reload_supervisor
    fi
    app_unset "$app" reverb
    app_unset "$app" reverb_port
    if [[ "$is_binary" == true ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/node.sh"
        _node_state_write "$app"
    fi
    _create_nginx_vhost "$app" "$domain" "$php_ver"
    reload_nginx || exit 1
    _reapply_ssl_if_present "$app"

    # Point broadcasting back where it was before Reverb took it over. Leaving
    # BROADCAST_CONNECTION=reverb behind would have every broadcast fail
    # against a server that is no longer running.
    local envf="/home/${app}/shared/.env" prev
    prev=$(app_get "$app" reverb_prev_broadcast)
    [[ -n "$prev" ]] || prev="log"
    _env_set_or_add "$envf" "BROADCAST_CONNECTION" "$prev"
    app_unset "$app" reverb_prev_broadcast
    # Only the two keys Cipi owns are dropped. The credentials stay: they are
    # what a re-enable — or a frontend bundle already built — depends on.
    _env_remove_keys "$envf" REVERB_SERVER_HOST REVERB_SERVER_PORT
    # Laravel Rust, Laravel Go: a restart on the other slot takes the program
    # out of Supervisor and gives the app the .env it no longer broadcasts from.
    if [[ "$is_binary" == true && -L "/home/${app}/current" ]]; then
        _node_switch "$app" current >/dev/null 2>&1 \
            || warn "The app was not restarted: cipi node restart ${app}"
    fi
    log_action "REVERB DISABLE: $app"
    success "Reverb disabled for '${app}' (broadcasting back to '${prev}')"
}

_app_reverb_status() {
    local app="${1:-}"
    [[ -z "$app" ]] && { error "Usage: cipi app reverb status <app>"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    local r p
    r=$(app_get "$app" reverb)
    p=$(app_get "$app" reverb_port)
    if [[ -z "$r" ]]; then
        echo -e "  Reverb: ${DIM}disabled${NC}"
        return 0
    fi
    echo -e "  Reverb: ${GREEN}enabled${NC} 127.0.0.1:${p}"
    supervisorctl status "${app}-reverb" 2>/dev/null || true

    local envf="/home/${app}/shared/.env"
    if [[ -f "$envf" ]]; then
        local host scheme pub_port key missing=""
        host=$(_env_read_key "$envf" REVERB_HOST 2>/dev/null || true)
        scheme=$(_env_read_key "$envf" REVERB_SCHEME 2>/dev/null || true)
        pub_port=$(_env_read_key "$envf" REVERB_PORT 2>/dev/null || true)
        key=$(_env_read_key "$envf" REVERB_APP_KEY 2>/dev/null || true)
        if [[ -n "$host" ]]; then
            local ws="ws"; [[ "$scheme" == "https" ]] && ws="wss"
            echo -e "  Clients dial: ${CYAN}${ws}://${host}:${pub_port:-443}/app/${key}${NC}"
        fi
        # A key that is present but empty is the state Laravel's own .env
        # stanza ships in, and it is just as fatal as a missing one — so test
        # the value, not whether the line exists.
        local k v
        for k in REVERB_APP_ID REVERB_APP_KEY REVERB_APP_SECRET; do
            v=$(_env_read_key "$envf" "$k" 2>/dev/null || true)
            [[ -n "$v" ]] || missing="${missing} ${k}"
        done
        if [[ -n "$missing" ]]; then
            warn "Missing in .env:${missing} — run: cipi app reverb enable ${app}"
        fi
        # A certificate added after Reverb was enabled leaves the .env on ws://
        # while nginx already serves wss:// — the browser then blocks the
        # connection as mixed content, with nothing in the Reverb log.
        local dom; dom=$(app_get "$app" domain)
        if app_has_tls "$app" && [[ "$scheme" != "https" ]]; then
            warn "This app has a certificate but REVERB_SCHEME is '${scheme:-unset}'"
            echo -e "  ${DIM}Re-run ${NC}cipi app reverb enable ${app}${DIM} to move it to wss://.${NC}"
        fi
    fi

    if _supervisor_fd_limit_active; then
        echo -e "  Open files: ${GREEN}${CIPI_WS_NOFILE}${NC} ${DIM}(supervisor)${NC}"
    else
        warn "Supervisor still runs with the default open-file limit (~1000 clients)"
        echo -e "  ${DIM}Apply it with: ${NC}systemctl restart supervisor${NC}"
    fi
}

# ── SCHEDULE ──────────────────────────────────────────────────

schedule_command() {
    local sub="${1:-}"; shift || true
    case "$sub" in
        status|on|off) _schedule_set "$sub" "$@" ;;
        *) error "Usage: cipi schedule status|on|off <app>"; exit 1 ;;
    esac
}

_schedule_crontab_write() {
    local app="$1" php_ver="$2" schedule_on="$3"
    local home="/home/${app}"
    local schedule_line=""
    if [[ "$schedule_on" == "on" ]]; then
        schedule_line="# Laravel Scheduler
* * * * * /usr/bin/php${php_ver} ${home}/current/artisan schedule:run >> /dev/null 2>&1$(schedule_heartbeat "$home")
"
    else
        schedule_line="# Laravel Scheduler (disabled by cipi schedule off)
"
    fi
    # The entries cipi.yml manages (tagged # cipi-yml) survive the rewrite;
    # until 5.8.2 `cipi schedule on|off` dropped them, and the next
    # `cipi yml plan` put them back as a change.
    local managed
    managed=$(crontab -u "$app" -l 2>/dev/null | grep '# cipi-yml$' || true)
    {
        cat <<CRON
${schedule_line}# Cipi deploy trigger (written by cipi/agent webhook)
* * * * * test -f ${home}/.deploy-trigger && mv -f ${home}/.deploy-trigger ${home}/.deploy-trigger.run && /usr/local/bin/cipi-app-deploy ${app} ${php_ver} webhook >/dev/null 2>&1
CRON
        [[ -n "$managed" ]] && printf '%s\n' "$managed"
    } | crontab -u "$app" -
}

_schedule_set() {
    local mode="$1" app="${2:-}"
    [[ -z "$app" ]] && { error "Usage: cipi schedule ${mode} <app>"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    [[ "$(app_get "$app" custom)" == "true" ]] && { error "Scheduler is only for Laravel apps"; exit 1; }
    local php_ver cur
    php_ver=$(app_get "$app" php)
    cur=$(app_get "$app" schedule)
    [[ -z "$cur" ]] && cur="on"

    if [[ "$mode" == "status" ]]; then
        local cron_has="no"
        crontab -u "$app" -l 2>/dev/null | grep -q 'schedule:run' && cron_has="yes"
        echo -e "  Schedule: ${CYAN}${cur}${NC}  (crontab schedule:run: ${cron_has})"
        return 0
    fi

    _schedule_crontab_write "$app" "$php_ver" "$mode"
    app_set "$app" schedule "$mode"
    log_action "SCHEDULE ${mode}: $app"
    success "Scheduler ${mode} for '${app}'"
}

# ── LIMITS ────────────────────────────────────────────────────

# cipi app limits <app> --disk=<GB>|none
# Stores the soft limit and says where the app stands. The alert comes from
# the monitor (check app_disk); nothing here stops the app from writing.
_app_disk_limit_set() {
    local app="$1" want="$2" gb
    case "$want" in
        none|off|0)
            app_unset "$app" disk_limit_gb
            log_action "APP DISK LIMIT: $app none"
            success "Disk limit removed for '${app}'"
            return 0
            ;;
    esac
    if [[ ! "$want" =~ ^[0-9]{1,6}(\.[0-9]{1,2})?$ ]]; then
        error "--disk takes a size in GB (e.g. 10 or 2.5), or none"
        exit 1
    fi
    # 2.50 → 2.5, 010 → 10: a plain JSON number.
    gb=$(awk -v v="$want" 'BEGIN { s = sprintf("%.2f", v); sub(/\.?0+$/, "", s); print s }')
    if [[ -z "$gb" || "$gb" == "0" ]]; then
        error "--disk must be greater than 0 (use none to remove the limit)"
        exit 1
    fi
    app_set_json "$app" disk_limit_gb "$gb"
    log_action "APP DISK LIMIT: $app ${gb} GB"
    success "Disk limit for '${app}': ${gb} GB (files + database)"

    # shellcheck source=/dev/null
    source "${CIPI_LIB}/disk.sh"
    local engine files_kb db_kb kb pct
    engine=$(app_get "$app" engine)
    read -r files_kb db_kb <<< "$(_disk_app_usage "$app" "$engine" "$(_disk_sql_sizes)")"
    kb=$((files_kb + db_kb))
    pct=$(_disk_limit_pct "$kb" "$gb")
    if awk -v kb="$kb" -v gb="$gb" 'BEGIN { exit !(kb > gb * 1048576) }'; then
        warn "It already uses $(_disk_gb "$kb") GB (${pct}%): the next monitor run sends the alert"
    else
        info "It uses $(_disk_gb "$kb") GB now (${pct}%)"
    fi
    echo -e "  ${DIM}Nothing is blocked at the limit: cipi monitor alerts (check app_disk), cipi disk shows it.${NC}"
}

app_limits() {
    local app="${1:-}"; shift || true
    [[ -z "$app" ]] && { error "Usage: cipi app limits <app> [--fpm-max-children=N [--force]] [--request-timeout=<seconds>] [--memory-limit=256M] [--octane-workers=N] [--worker-procs=N] [--disk=<GB>|none]"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    parse_args "$@"
    # --fpm-timeout: the name the request for it used (#634).
    [[ -z "${ARG_request_timeout:-}" && -n "${ARG_fpm_timeout:-}" ]] && ARG_request_timeout="${ARG_fpm_timeout}"

    # Soft disk limit in GB (files + database). Kept apart from .limits: that
    # object is what cipi.yml reconciles, and the app's own repository must not
    # be able to raise the space its host grants it. It restarts nothing.
    local disk_changed=false
    if [[ -n "${ARG_disk:-}" ]]; then
        _app_disk_limit_set "$app" "${ARG_disk}"
        disk_changed=true
    fi

    local changed=false timeout_changed=false fpm_forced=""
    local limits limits_before
    limits=$(vault_read apps.json | jq -c --arg a "$app" '.[$a].limits // {}')
    limits_before="$limits"

    if [[ -n "${ARG_fpm_max_children:-}" ]]; then
        [[ "${ARG_fpm_max_children}" =~ ^[0-9]{1,6}$ ]] || { error "--fpm-max-children must be a number"; exit 1; }
        ARG_fpm_max_children=$((10#${ARG_fpm_max_children}))
        # What a pool may have follows the server's RAM (fpm_children_cap,
        # common.sh). Over it: the cap, said — or the number asked for with
        # --force, which is for the server's shell and not for the panel.
        local fpm_cap; fpm_cap=$(fpm_children_cap)
        fpm_forced=false
        if (( ARG_fpm_max_children > fpm_cap )); then
            if [[ "${ARG_force:-}" == "true" && "${SUDO_USER:-}" != "www-data" ]]; then
                fpm_forced=true
                warn "--fpm-max-children=${ARG_fpm_max_children} is over what this server's RAM gives a pool (${fpm_cap}): set, with --force" >&2
            else
                [[ "${ARG_force:-}" == "true" ]] && warn "--force is for the server's shell: the panel stays within the cap" >&2
                # Not in silence: what is written is not what was asked.
                warn "--fpm-max-children=${ARG_fpm_max_children} is over what a pool may have on this server: ${fpm_cap} is set ($(( ($(server_ram_mb) + 512) / 1024 )) GB of RAM, ${FPM_CHILD_MB} MB a child; more with --force)" >&2
                ARG_fpm_max_children=$fpm_cap
            fi
        fi
        if (( ARG_fpm_max_children < 1 )); then
            warn "--fpm-max-children=${ARG_fpm_max_children}: a pool has one process at least — 1 is set" >&2
            ARG_fpm_max_children=1
        fi
        limits=$(echo "$limits" | jq -c --argjson n "${ARG_fpm_max_children}" '.fpm_max_children = $n')
        changed=true
    fi
    if [[ -n "${ARG_request_timeout:-}" ]]; then
        # One number for the two things that stop a long request: PHP-FPM's
        # request_terminate_timeout and what nginx waits for the answer.
        local rt_before rt_after
        rt_before=$(jq -r '.request_timeout // empty' <<< "$limits_before")
        if [[ "${ARG_request_timeout}" == "default" || "${ARG_request_timeout}" == "none" ]]; then
            limits=$(echo "$limits" | jq -c 'del(.request_timeout)')
        else
            [[ "${ARG_request_timeout}" =~ ^[0-9]{1,5}$ ]] && (( 10#${ARG_request_timeout} >= 10 && 10#${ARG_request_timeout} <= 86400 )) \
                || { error "--request-timeout is a number of seconds, 10 to 86400 (a day) — or 'default' for ${APP_REQUEST_TIMEOUT}"; exit 1; }
            [[ "$(app_get "$app" runtime)" != "node" ]] \
                || { error "'${app}' is a Node app: there is no PHP-FPM pool behind its site to give a time limit to"; exit 1; }
            limits=$(echo "$limits" | jq -c --argjson n "$((10#${ARG_request_timeout}))" '.request_timeout = $n')
        fi
        rt_after=$(jq -r '.request_timeout // empty' <<< "$limits")
        if [[ "$rt_after" != "$rt_before" ]]; then changed=true; timeout_changed=true; fi
    fi
    if [[ -n "${ARG_memory_limit:-}" ]]; then
        [[ "${ARG_memory_limit}" =~ ^[0-9]+[MmGg]?$ ]] || { error "Invalid --memory-limit"; exit 1; }
        limits=$(echo "$limits" | jq -c --arg v "${ARG_memory_limit}" '.memory_limit = $v')
        changed=true
    fi
    if [[ -n "${ARG_octane_workers:-}" ]]; then
        [[ "${ARG_octane_workers}" =~ ^[0-9]+$ ]] || { error "--octane-workers must be a number"; exit 1; }
        if (( ARG_octane_workers > 16 )); then
            warn "--octane-workers=${ARG_octane_workers} is over what an app may have: 16 is set" >&2
            ARG_octane_workers=16
        fi
        if (( ARG_octane_workers < 1 )); then
            warn "--octane-workers=${ARG_octane_workers}: one worker at least — 1 is set" >&2
            ARG_octane_workers=1
        fi
        limits=$(echo "$limits" | jq -c --argjson n "${ARG_octane_workers}" '.octane_workers = $n')
        changed=true
    fi
    if [[ -n "${ARG_worker_procs:-}" ]]; then
        [[ "${ARG_worker_procs}" =~ ^[0-9]+$ ]] || { error "--worker-procs must be a number"; exit 1; }
        if (( ARG_worker_procs > 20 )); then
            warn "--worker-procs=${ARG_worker_procs} is over what an app may have: 20 is set" >&2
            ARG_worker_procs=20
        fi
        if (( ARG_worker_procs < 1 )); then
            warn "--worker-procs=${ARG_worker_procs}: one process at least — 1 is set" >&2
            ARG_worker_procs=1
        fi
        limits=$(echo "$limits" | jq -c --argjson n "${ARG_worker_procs}" '.worker_procs = $n')
        changed=true
    fi

    if [[ "$changed" == false ]]; then
        [[ "$disk_changed" == true ]] && return 0
        local disk_limit; disk_limit=$(app_get "$app" disk_limit_gb)
        echo -e "\n${BOLD}Limits — ${app}${NC}"
        echo "$limits" | jq -r 'to_entries[] | "  \(.key): \(.value)"' 2>/dev/null || echo "  (defaults)"
        [[ -n "$disk_limit" ]] && echo "  disk: ${disk_limit} GB"
        echo -e "  ${DIM}fpm_max_children default 5 (max $(fpm_children_cap) on this server: $(( ($(server_ram_mb) + 512) / 1024 )) GB of RAM at ${FPM_CHILD_MB} MB a child — more with --force)${NC}"
        [[ "$(app_get "$app" fpm_children_forced)" == "true" ]] && echo -e "  ${DIM}  set over that with --force: kept as it is${NC}"
        echo -e "  ${DIM}request_timeout default ${APP_REQUEST_TIMEOUT} seconds — PHP-FPM stops a request there, nginx waits as long (--request-timeout=<seconds>|default)${NC}"
        echo -e "  ${DIM}memory_limit default 256M${NC}"
        echo -e "  ${DIM}octane_workers default 2 (max 16)${NC}"
        echo -e "  ${DIM}worker_procs default 1 (max 20)${NC}"
        echo -e "  ${DIM}disk default none — soft limit in GB, alerts only (--disk=<GB>|none)${NC}"
        echo ""
        return 0
    fi

    app_set_json "$app" limits "$limits"
    local php_ver domain
    php_ver=$(app_get "$app" php)
    domain=$(app_get "$app" domain)

    # nginx waits for the app as long as the app may take: the vhost first,
    # and everything back as it was if nginx will not have it.
    if [[ "$timeout_changed" == true ]]; then
        _create_nginx_vhost "$app" "$domain" "$php_ver"
        if ! reload_nginx; then
            app_set_json "$app" limits "$limits_before"
            _create_nginx_vhost "$app" "$domain" "$php_ver" || true
            error "nginx refused the vhost — the limits are as they were"
            exit 1
        fi
    fi
    # Over the cap on purpose, or back within it: remembered with the app, so
    # that the pool is written the same way every time it is written again.
    if [[ "$fpm_forced" == "true" ]]; then app_set "$app" fpm_children_forced true
    elif [[ "$fpm_forced" == "false" ]]; then app_unset "$app" fpm_children_forced
    fi

    # An Octane app has a pool too — it answers while Octane restarts — and
    # its requests stop there at the same time.
    if [[ -z "$(app_get "$app" octane)" || "$timeout_changed" == true ]]; then
        _create_fpm_pool "$app" "$php_ver"
        reload_php_fpm "$php_ver" || true
    fi

    # Rebuild octane / default worker procs when relevant
    if [[ -n "$(app_get "$app" octane)" ]]; then
        local port; port=$(app_get "$app" octane_port)
        supervisorctl stop "${app}-octane" 2>/dev/null || true
        _supervisor_remove_program "$app" "${app}-octane"
        _create_supervisor_octane "$app" "$php_ver" "$port"
    fi
    if [[ "$(app_get "$app" horizon)" != "true" ]] && grep -q "\[program:${app}-worker-default\]" "/etc/supervisor/conf.d/${app}.conf" 2>/dev/null; then
        supervisorctl stop "${app}-worker-default:"* 2>/dev/null || true
        _supervisor_remove_program "$app" "${app}-worker-default"
        _create_supervisor_worker "$app" "$php_ver" "default"
    fi
    reload_supervisor
    log_action "APP LIMITS: $app $limits"
    success "Limits updated for '${app}'"
    if [[ "$timeout_changed" == true ]]; then _app_request_timeout_note "$app"; fi
    if [[ -n "${ARG_fpm_max_children:-}" ]]; then _app_fpm_total_note; fi
    return 0
}

# PHP has a clock of its own, max_execution_time (300 in Cipi's php.ini): a
# script that computes for longer than that is stopped by PHP whatever the
# pool and nginx allow. Said when the app was given more than it.
_app_request_timeout_note() {   # <app>
    local app="$1" t met
    t=$(app_request_timeout "$app")
    if [[ -n "$(app_get "$app" octane)" ]]; then
        info "nginx waits ${t}s for '${app}'. Octane has its own limit for a request: max_execution_time in config/octane.php"
        return 0
    fi
    info "A request of '${app}' may take ${t}s: PHP-FPM stops it there, and nginx waits as long"
    met=$(vault_read apps.json | jq -r --arg a "$app" '.[$a].ini.max_execution_time // empty' 2>/dev/null || true)
    [[ "$met" =~ ^[0-9]+$ ]] || met=300
    if (( met != 0 && met < t )); then
        echo -e "  PHP's own max_execution_time is ${met}s for it: a script that computes for longer is stopped by PHP first. With it: ${CYAN}cipi ini set max_execution_time=${t} --app=${app}${NC}"
    fi
    return 0
}

# Every pool at its max_children at once: more than the server has? Said, and
# nothing is refused — a pool only grows under load, and that is the admin's call.
_app_fpm_total_note() {
    local total ram need
    total=$(vault_read apps.json | jq -r '[to_entries[] | select((.value.octane // "") == "" and (.value.runtime // "") != "node") | (.value.limits.fpm_max_children // 5) | tonumber? // 5] | add // 0' 2>/dev/null || echo 0)
    [[ "$total" =~ ^[0-9]+$ ]] || return 0
    ram=$(server_ram_mb); need=$(( total * FPM_CHILD_MB ))
    if (( need > ram )); then
        warn "The PHP-FPM pools of this server may now have ${total} children in all: about $(( (need + 512) / 1024 )) GB at ${FPM_CHILD_MB} MB a child, and it has $(( (ram + 512) / 1024 )) GB of RAM. Nothing is blocked: a pool grows only under load."
    fi
    return 0
}

# ── JIT (cipi app jit) ────────────────────────────────────────
#
#   cipi app jit <app> [status] [--json]
#   cipi app jit <app> on [--mode=tracing|function] [--buffer=128M]
#   cipi app jit <app> off
#
# Per app, PHP-FPM or Octane (see "JIT, per app" in common.sh for where the
# settings go). Before anything is written the PHP that will run the app is
# asked to start with JIT the same way (its CLI for PHP-FPM, the FrankenPHP
# binary for Octane): a build without JIT, or an extension that turns it off
# (Xdebug, pcov), refuses here instead of in production. After the restart
# the app's runtime has to be up — PHP-FPM active, Octane answering on its
# port — or the previous setting is put back and restarted.
#
# What JIT does for a Laravel app depends on the app: it compiles PHP code,
# so CPU-bound work (heavy computation, large collections, templating) gains,
# and a request that waits on the database or an API gains little. Measure it.

_app_jit_valid_mode()   { [[ "${1:-}" == tracing || "${1:-}" == function ]]; }
_app_jit_valid_buffer() {
    local b; b=$(jit_size_bytes "${1:-}" 2>/dev/null) || return 1
    (( b >= 16 * 1024 * 1024 && b <= 1024 * 1024 * 1024 ))
}

# convert: the setting was checked against the other runtime.
_app_jit_drop_on_convert() {
    if [[ -n "$(app_jit_mode "$1")" ]]; then
        app_unset "$1" jit
        info "JIT turned off by the conversion — turn it on again for the new runtime: cipi app jit $1 on"
    fi
    return 0
}

# The binary an Octane app starts (pin, or the release's own); nothing if none.
# frankenphp.sh is sourced by app_jit: here it would be in a $( ) subshell.
_app_jit_octane_bin() {
    fphp_app_binary "$1"
}

# Asks a PHP to start with JIT in <mode>. Prints why not, returns 1.
_app_jit_preflight() {   # <app> <runtime fpm|octane> <php version or binary> <mode>
    local app="$1" rt="$2" target="$3" mode="$4" out code
    code='$s = function_exists("opcache_get_status") ? opcache_get_status(false) : false;
          echo (is_array($s) && !empty($s["jit"]["enabled"]) && !empty($s["jit"]["on"])) ? "jit-ok" : "jit-no";'
    if [[ "$rt" == fpm ]]; then
        out=$(timeout 20 "php${target}" -d opcache.enable_cli=1 -d opcache.jit_buffer_size=32M -d "opcache.jit=${mode}" -r "$code" 2>&1 < /dev/null || true)
    else
        # `frankenphp php-cli` runs a script file; the settings come the way
        # Octane's come, through PHP_INI_SCAN_DIR. As the app user, without a
        # terminal (see _php_frankenphp_report).
        local d; d=$(mktemp -d) || return 1
        chmod 755 "$d"
        printf 'opcache.enable_cli = 1\nopcache.jit_buffer_size = 32M\nopcache.jit = %s\n' "$mode" > "${d}/jit.ini"
        printf '<?php\n%s\n' "$code" > "${d}/check.php"
        chmod 644 "${d}/jit.ini" "${d}/check.php"
        out=$(runuser -u "$app" -- setsid -w timeout 20 env "PHP_INI_SCAN_DIR=:${d}" "$target" php-cli "${d}/check.php" 2>&1 < /dev/null || true)
        rm -rf "$d"
    fi
    grep -q 'jit-ok' <<< "$out" && return 0
    echo "$(grep -v '^[[:space:]]*$' <<< "$out" | grep -v 'jit-no' | head -n 3 | tr '\n' ' ')"
    return 1
}

_app_jit_status() {   # <app>
    local app="$1" rt="fpm" mode buf php bin probe="" note="" supported=true
    [[ -n "$(app_get "$app" octane)" ]] && rt="octane"
    mode=$(app_jit_mode "$app"); buf=$(app_jit_buffer "$app")
    php=$(app_get "$app" php)
    if [[ "$rt" == octane ]]; then
        bin=$(_app_jit_octane_bin "$app")
        if [[ -n "$bin" ]] && probe=$(fphp_probe "$bin" "$app"); then php="${probe#* }"; else note="no FrankenPHP binary yet"; fi
    else
        version_at_least "$php" 8.0 || { supported=false; note="PHP ${php} has no JIT"; }
        jit_fpm_global_disabled "$php" && { supported=false; note="opcache.jit=disable server-wide (cipi ini unset opcache.jit)"; }
    fi
    if [[ "${ARG_json:-}" == true ]]; then
        jq -n --arg a "$app" --arg rt "$rt" --arg php "$php" --arg m "$mode" --arg b "${buf:-$JIT_DEFAULT_BUFFER}"               --argjson sup "$supported" --arg n "$note"             '{app: $a, runtime: $rt, php: $php, enabled: ($m != ""), mode: (if $m == "" then null else $m end),
              buffer: (if $m == "" then null else $b end), supported: $sup, note: (if $n == "" then null else $n end)}'
        return 0
    fi
    echo -e "\n${BOLD}JIT — ${app}${NC} ${DIM}(${rt}, PHP ${php})${NC}"
    if [[ -n "$mode" ]]; then
        echo -e "  State   ${GREEN}on${NC}  mode=${mode}  buffer=${buf:-$JIT_DEFAULT_BUFFER}"
    else
        echo -e "  State   ${DIM}off${NC}"
    fi
    [[ -n "$note" ]] && echo -e "  ${YELLOW}${note}${NC}"
    echo -e "  ${DIM}cipi app jit ${app} on [--mode=tracing|function] [--buffer=128M]  ·  cipi app jit ${app} off${NC}"
    echo ""
    return 0
}

# Applies the app's current .jit to its runtime and checks it came up.
_app_jit_apply() {   # <app>
    local app="$1" v rc=0
    v=$(app_get "$app" php)
    if [[ -n "$(app_get "$app" octane)" ]]; then
        declare -f fphp_octane_restart >/dev/null 2>&1 || source "${CIPI_LIB}/frankenphp.sh"
        fphp_octane_restart "$app" || rc=$?
        [[ "$rc" -eq 2 ]] && { info "${app}-octane is not running — the setting applies at its next start"; return 0; }
        fphp_octane_verify "$app"
        return
    fi
    _create_fpm_pool "$app" "$v"
    if ! "php-fpm${v}" -t &>/dev/null && ! "/usr/sbin/php-fpm${v}" -t &>/dev/null; then
        error "php-fpm${v} -t refuses the configuration"
        return 1
    fi
    step "Restarting php${v}-fpm (every app on PHP ${v} is interrupted for a moment)..."
    systemctl restart "php${v}-fpm" 2>/dev/null || return 1
    sleep 1
    systemctl is-active --quiet "php${v}-fpm"
}

app_jit() {
    local app="${1:-}"; shift || true
    local usage="Usage: cipi app jit <app> [status|on|off] [--mode=tracing|function] [--buffer=128M] [--json]"
    [[ -n "$app" && "$app" != --* ]] || { error "$usage"; exit 1; }
    app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    local action="status"
    case "${1:-}" in
        on|enable)   action=on; shift ;;
        off|disable) action=off; shift ;;
        status)      shift ;;
        ""|--*)      ;;
        *) error "$usage"; exit 1 ;;
    esac
    parse_args "$@"
    declare -f fphp_app_binary >/dev/null 2>&1 || source "${CIPI_LIB}/frankenphp.sh"
    if [[ "$(app_get "$app" runtime)" == "node" ]]; then
        error "'${app}' is a Node app: its requests are not answered by PHP"
        exit 1
    fi
    [[ "$action" == status ]] && { _app_jit_status "$app"; return 0; }

    local rt="fpm" v prev mode buf target reason
    [[ -n "$(app_get "$app" octane)" ]] && rt="octane"
    v=$(app_get "$app" php)
    prev=$(vault_read apps.json | jq -c --arg a "$app" '.[$a].jit // empty')

    if [[ "$action" == off ]]; then
        [[ -z "$prev" ]] && { info "JIT is already off for '${app}'"; return 0; }
        app_unset "$app" jit
        if ! _app_jit_apply "$app"; then
            error "'${app}' did not come back after JIT was turned off — check its logs"
            exit 1
        fi
        log_action "APP JIT: ${app} off"
        cipi_notify "Cipi JIT off: ${app} on $(hostname)"             "JIT was turned off for an app.\n\nServer: $(hostname)\nApp: ${app}\nRuntime: ${rt}\nTime: $(notify_now)" app_jit
        success "JIT off for '${app}'"
        return 0
    fi

    mode="${ARG_mode:-tracing}"; buf="${ARG_buffer:-$JIT_DEFAULT_BUFFER}"
    _app_jit_valid_mode "$mode" || { error "--mode: tracing or function"; exit 1; }
    _app_jit_valid_buffer "$buf" || { error "--buffer: a size from 16M to 1G (e.g. 128M)"; exit 1; }
    buf=$(echo "$buf" | tr '[:lower:]' '[:upper:]')
    if [[ "$prev" == "$(jq -nc --arg m "$mode" --arg b "$buf" '{mode: $m, buffer: $b}')" ]]; then
        info "JIT is already on for '${app}' (mode=${mode}, buffer=${buf})"
        return 0
    fi

    if [[ "$rt" == fpm ]]; then
        version_at_least "$v" 8.0 || { error "PHP ${v} has no JIT (8.0 and later)"; exit 1; }
        if jit_fpm_global_disabled "$v"; then
            error "opcache.jit = disable is set server-wide for PHP ${v} (cipi ini). Remove it first: cipi ini unset opcache.jit"
            exit 1
        fi
        target="$v"
    else
        target=$(_app_jit_octane_bin "$app")
        [[ -n "$target" ]] || { error "'${app}' has no FrankenPHP binary yet — deploy it (or cipi frankenphp upgrade ${app}) first"; exit 1; }
    fi
    step "Checking that PHP starts with JIT (${mode})..."
    if ! reason=$(_app_jit_preflight "$app" "$rt" "$target" "$mode"); then
        error "JIT does not start on this PHP${reason:+: ${reason}}"
        error "Usual causes: an extension that replaces the executor (Xdebug, pcov), or a PHP built without JIT."
        exit 1
    fi
    if [[ "$rt" == fpm ]]; then
        local ov; ov=$(vault_read apps.json | jq -r --arg a "$app" '.[$a].ini["opcache.enable"] // empty')
        [[ "$(printf '%s' "$ov" | tr '[:upper:]' '[:lower:]')" =~ ^(off|0|false|no)$ ]] \
            && warn "OPcache is off for '${app}' (cipi ini) — JIT needs it: cipi ini unset opcache.enable --app=${app}"
    fi

    app_set_json "$app" jit "$(jq -nc --arg m "$mode" --arg b "$buf" '{mode: $m, buffer: $b}')"
    if ! _app_jit_apply "$app"; then
        warn "'${app}' did not come up with JIT — putting the previous setting back"
        if [[ -n "$prev" ]]; then app_set_json "$app" jit "$prev"; else app_unset "$app" jit; fi
        _app_jit_apply "$app" || warn "'${app}' does not answer with the previous setting either — check its logs"
        exit 1
    fi
    log_action "APP JIT: ${app} on mode=${mode} buffer=${buf}"
    cipi_notify "Cipi JIT on: ${app} on $(hostname)" \
        "JIT was turned on for an app.\n\nServer: $(hostname)\nApp: ${app}\nRuntime: ${rt}\nMode: ${mode}\nBuffer: ${buf}\nTime: $(notify_now)" app_jit
    success "JIT on for '${app}' (mode=${mode}, buffer=${buf})"
    [[ "$rt" == fpm ]] && echo -e "  ${DIM}The buffer is shared by every app on PHP ${v} with JIT; the largest asked for is used.${NC}"
    return 0
}

# ── CLONE / STAGING ───────────────────────────────────────────

# stdin: the source app's .env. Carries its non-secret keys into the clone's
# (keep new APP_KEY / DB_* / CIPI_*). Runs as the clone's user.
_app_clone_env_copy() {
    local dst_env="$1" line key
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || continue
        key="${line%%=*}"
        case "$key" in
            # REVERB_*/VITE_REVERB_* are deliberately not carried over: the
            # clone gets its own port, its own credentials and its own
            # domain below. Copying them would point a staging clone's
            # frontend at the production socket and hand it the production
            # app secret.
            #
            # MEILISEARCH_*/SCOUT_PREFIX are excluded for a sharper reason:
            # the source's key is scoped to the source's index prefix, so a
            # clone that inherited it would not fail — it would reindex
            # straight into production's indexes. The clone gets its own
            # key and prefix below.
            # APP_ENV is the clone's own label (--env), already in its .env.
            APP_KEY|APP_ENV|APP_URL|DB_*|DATABASE_URL|CIPI_*|OCTANE_*|REVERB_*|VITE_REVERB_*) continue ;;
            MEILISEARCH_*|SCOUT_PREFIX) continue ;;
            # The source's own keys in the cache: with them the clone would read
            # and overwrite the source's, where the two share a Valkey. Below it
            # gets its own.
            CACHE_PREFIX) continue ;;
            # The clone has a Valkey of its own (or the shared one, as its
            # .env already says): the source's host, port and password would
            # put a staging copy on production's cache, sessions and queues.
            REDIS_HOST|REDIS_PORT|REDIS_PASSWORD|REDIS_USERNAME|REDIS_URL) continue ;;
            # The clone's worker reads the database, as a new app's does:
            # with the source's redis here its jobs waited where nothing read
            # them. cipi worker redis enable <clone> moves both.
            QUEUE_CONNECTION) case "${line#*=}" in redis*|\"redis\"*|\'redis\'*) continue ;; esac ;;
        esac
        _env_set_or_add "$dst_env" "$key" "${line#*=}"
        case "$line" in
            CACHE_STORE=redis|CACHE_DRIVER=redis) _env_set_or_add "$dst_env" CACHE_PREFIX "$(basename "${dst_env%/shared/.env}")-cache-" ;;
        esac
    done
}

app_clone() {
    local src="${1:-}"; shift || true
    [[ -z "$src" ]] && { error "Usage: cipi app clone <src> --domain=D [--name=] [--branch=] [--env=] [--with-db|--no-db]"; exit 1; }
    app_exists "$src" || { error "Source app '$src' not found"; exit 1; }
    parse_args "$@"

    local domain="${ARG_domain:-}"
    [[ -z "$domain" ]] && { error "--domain is required"; exit 1; }
    validate_domain_or_wildcard "$domain" || { error "Invalid domain '${domain}'"; exit 1; }
    domain_is_used_by_other_app "$domain" && { error "Domain '${domain}' is already used by app '${DOMAIN_USED_BY_APP}'"; exit 1; }
    domain_is_used_by_panel "$domain" && { error "Domain '${domain}' is used by ${DOMAIN_USED_BY_PANEL}: the panel has a domain of its own"; exit 1; }

    local name="${ARG_name:-}"
    if [[ -z "$name" ]]; then
        name=$(echo "$domain" | sed 's/[^a-z0-9]//g' | cut -c1-16)
        [[ ${#name} -lt 3 ]] && name="stg${RANDOM}"
    fi
    validate_username "$name" || { error "Invalid username '${name}'"; exit 1; }
    app_exists "$name" && { error "App '${name}' already exists"; exit 1; }
    id "$name" &>/dev/null && { error "User '${name}' already exists"; exit 1; }

    # A custom app — files in htdocs, linked databases — has a clone of its
    # own (_app_clone_custom); a Node app has releases and a preview of a branch.
    local src_custom=false src_fw
    if [[ "$(app_get "$src" custom)" == "true" ]]; then
        [[ "$(app_get "$src" runtime)" == "node" ]] && { error "A Node app is cloned as a preview of a branch: cipi preview create ${src} <branch>"; exit 1; }
        # WordPress and Symfony are releases of a repository, not a folder:
        # their copy with the data is the preview of a branch.
        src_fw=$(app_framework "$src")
        if [[ -n "$src_fw" ]]; then
            [[ "$src_fw" == "wordpress" ]] && src_fw="WordPress" || src_fw="Symfony"
            error "A ${src_fw} app is cloned as a preview of a branch, with a copy of its database: cipi preview create ${src} <branch> --db=copy"
            exit 1
        fi
        src_custom=true
    fi

    local branch php_ver engine repo with_db="true" env_label
    branch="${ARG_branch:-$(app_get "$src" branch)}"
    # A clone is usually the staging copy: --env names it; without the flag
    # it keeps the source's label.
    [[ "${ARG_env:-}" == "true" ]] && { error "--env needs a value: --env=staging"; exit 1; }
    env_label="${ARG_env:-$(app_env_label "$src")}"
    validate_env_label "$env_label" || { error "Invalid --env '${env_label}'. ${ENV_LABEL_HELP}"; exit 1; }
    php_ver=$(app_get "$src" php)
    engine=$(app_get "$src" engine); [[ -z "$engine" ]] && engine="mariadb"
    repo=$(app_get "$src" repository)
    [[ "${ARG_no_db:-}" == "true" ]] && with_db="false"
    [[ "${ARG_with_db:-}" == "true" ]] && with_db="true"
    if [[ "$src_custom" == true ]]; then
        _app_clone_custom "$src" "$name" "$domain" "$env_label" "$with_db"
        return 0
    fi

    local create_args=(--user="$name" --domain="$domain" --repository="$repo" --branch="$branch" --env="$env_label" --php="$php_ver" --engine="$engine")
    if [[ -n "$(app_get "$src" octane)" ]]; then
        create_args+=(--octane=frankenphp)
    else
        # The clone runs the PHP files its source runs (cipi php entry): the
        # same list, or every .php where the source has none.
        local src_entry; src_entry=$(app_php_entry "$src")
        create_args+=(--php-entry="${src_entry:-off}")
    fi
    local src_shared; src_shared=$(app_get "$src" shared_dirs)
    [[ -n "$src_shared" ]] && create_args+=(--shared-dirs="$src_shared")
    # The source's data in SQLite: the clone's too, in a file of its own. In a
    # database elsewhere: never that one — the clone gets what a new app gets
    # here, or the one given (--db-host=).
    local src_db_at; src_db_at=$(app_get "$src" db_at)
    if [[ "$src_db_at" == "sqlite" && -z "${ARG_db_host+x}" ]]; then create_args+=(--sqlite); fi

    info "Cloning '${src}' → '${name}' (${domain})..."
    app_create "${create_args[@]}"

    app_set "$name" cloned_from "$src"

    # Copy non-secret env keys from source (keep new APP_KEY / DB_* / CIPI_*)
    local src_env="/home/${src}/shared/.env"
    local dst_env="/home/${name}/shared/.env"
    if [[ -f "$src_env" && -f "$dst_env" ]]; then
        # The source .env is read as the source app's user, the clone's is
        # written as the clone's — in one go (app_call in common.sh).
        { app_read "$src" "$src_env" || true; } \
            | app_call "$name" "_app_clone_env_copy _env_set_or_add" _app_clone_env_copy "$dst_env"
        _env_set_or_add "$dst_env" "APP_URL" "https://$(domain_url_host "$domain")"
    fi

    # A clone of a Reverb app gets its own Reverb, the way it gets its own
    # Octane. Without this the copied BROADCAST_CONNECTION=reverb would point
    # at a server that does not exist on the clone.
    if [[ -n "$(app_get "$src" reverb)" ]]; then
        _app_reverb_enable "$name"
    fi

    # Same for search: the copied SCOUT_DRIVER=meilisearch has no key behind it
    # until the clone gets one of its own, scoped to its own prefix.
    # _search_enable exits on failure, so it runs in a subshell — a search that
    # cannot be set up must not abort a clone that is otherwise complete.
    if [[ -n "$(app_get "$src" search)" && -f "$dst_env" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/search.sh"
        if _search_running; then
            ( _search_enable "$name" ) || warn "Could not enable search for '${name}' — run: cipi search enable ${name}"
        else
            _env_set_or_add "$dst_env" "SCOUT_DRIVER" "database"
            warn "meilisearch is not running — '${name}' was left on SCOUT_DRIVER=database"
        fi
    fi

    if [[ "$with_db" == "true" && ( -n "$src_db_at" || -n "$(app_get "$name" db_at)" ) ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/app-db.sh"
        if [[ "$src_db_at" == "sqlite" && "$(app_get "$name" db_at)" == "sqlite" ]]; then
            local dump; dump="/var/log/cipi/backups/sqlite_${src}_clone_$(date +%Y%m%d_%H%M%S).sqlite.gz"
            mkdir -p /var/log/cipi/backups
            step "Copying the SQLite database of ${src} → ${name}..."
            if app_db_sqlite_dump "$src" "$dump" && app_db_sqlite_restore "$name" "$dump"; then
                success "Database cloned"
            else
                warn "The database could not be copied — '${name}' has an empty one"
            fi
            rm -f "$dump"
        else
            warn "The data of '${src}' was not copied: $(app_db_words "$src"); '${name}': $(app_db_words "$name")"
        fi
    elif [[ "$with_db" == "true" ]]; then
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/db.sh"
        local dump="/var/log/cipi/backups/${engine}_${src}_clone_$(date +%Y%m%d_%H%M%S).sql.gz"
        mkdir -p /var/log/cipi/backups
        step "Copying database ${src} → ${name}..."
        if db_dump_database "$engine" "$src" "$dump"; then
            if db_restore_database "$engine" "$name" "$dump"; then
                success "Database cloned"
            else
                warn "DB restore failed — empty DB left in place"
            fi
        else
            warn "DB dump failed — empty DB left in place"
        fi
    fi

    # Optional: copy node_build / schedule / limits / predeploy_snapshot
    local nb sch snap
    nb=$(app_get "$src" node_build)
    [[ -n "$nb" ]] && app_set "$name" node_build "$nb" && _sync_node_build_script "$name"
    sch=$(app_get "$src" schedule); [[ -n "$sch" ]] && app_set "$name" schedule "$sch"
    snap=$(app_get "$src" predeploy_snapshot); [[ -n "$snap" ]] && app_set "$name" predeploy_snapshot "$snap"
    local lim
    lim=$(vault_read apps.json | jq -c --arg a "$src" '.[$a].limits // empty')
    [[ -n "$lim" && "$lim" != "null" ]] && app_set_json "$name" limits "$lim"
    # A staging copy answers on the FrankenPHP build production runs — when
    # that build may be given to another app (not one adopted from the
    # source's own release).
    if [[ -n "$(app_get "$src" octane)" ]]; then
        declare -f fphp_app_build >/dev/null 2>&1 || source "${CIPI_LIB}/frankenphp.sh"
        local sb; sb=$(fphp_app_build "$src")
        if [[ -n "$sb" ]] && fphp_build_trusted_for "$sb" "$name"; then
            fphp_app_set "$name" "$sb" && info "FrankenPHP: '${name}' pinned to ${sb}, as '${src}'"
        fi
    fi

    log_action "APP CLONE: $src → $name domain=$domain"
    success "Cloned '${src}' → '${name}'. Deploy when ready: cipi deploy ${name}"
}

# ── CLONE OF A CUSTOM APP ─────────────────────────────────────
# A custom app (cipi app create --custom) is its files in ~/htdocs — uploaded
# over SFTP, or deployed from a repository — and the databases linked to it.
# Its clone (a demo, a staging copy) is a custom app of its own: the same PHP,
# document root and PHP entry list, a copy of htdocs, and for each database a
# new one, with the data unless --no-db.
#
# What must not happen is a clone that writes into the source's database: its
# files name it. Cipi does not keep those passwords — the app's own config
# does — so the clone's database user is given the password of the source's
# (db_user_auth_copy: its hash), and in the copied files the lines that set
# the database and its user (wp-config.php's DB_NAME and DB_USER, an .env's
# DB_DATABASE, a DSN's dbname=…) are pointed at the clone's. What is still
# found naming the source's database afterwards is listed, as is a password
# that could not be carried over.

# Run as the clone's user (app_call), in the copy: the files of the database
# settings, each line that names the database or the user rewritten. Prints
# "changed <file>" and, after, "left <file>:<line>" for what still names the
# source's database on a line about databases.
_app_clone_db_refs() {   # <dir> <old db> <new db> <old user> <new user>
    local dir="$1" od="$2" nd="$3" ou="$4" nu="$5" f key script t
    key='([Dd][Bb]|DATABASE|[Dd]atabase|[Dd][Bb][Nn]ame|USER|[Uu]ser|USERNAME|[Uu]sername|mysql:|pgsql:|postgres|mariadb:|sqlsrv:)'
    script=""
    for t in "${od}:${nd}" "${ou}:${nu}"; do
        local o="${t%%:*}" n="${t#*:}"
        [[ -n "$o" && "$o" != "$n" ]] || continue
        script+="s/(['\"])${o}(['\"])/\\1${n}\\2/g; "
        script+="s/(=[[:space:]]*)${o}([[:space:]]*(#.*)?)\$/\\1${n}\\2/; "
        script+="s/(dbname=)${o}([^A-Za-z0-9_]|\$)/\\1${n}\\2/g; "
        script+="s#(://)${o}([:@])#\\1${n}\\2#g; "
        script+="s#(@[^/[:space:]'\"]*/)${o}([?'\"[:space:]]|\$)#\\1${n}\\2#g; "
    done
    [[ -n "$script" ]] || return 0
    while IFS= read -r -d '' f; do
        grep -qE "$key" "$f" 2>/dev/null || continue
        grep -qE "(^|[^A-Za-z0-9_])(${od}|${ou})([^A-Za-z0-9_]|\$)" "$f" 2>/dev/null || continue
        cp -p "$f" "${f}.cipi-clone" 2>/dev/null || continue
        sed -E -i "/${key}/{ ${script} }" "$f" 2>/dev/null || { mv -f "${f}.cipi-clone" "$f"; continue; }
        if cmp -s "$f" "${f}.cipi-clone"; then rm -f "${f}.cipi-clone"; else rm -f "${f}.cipi-clone"; echo "changed ${f#"${dir}/"}"; fi
    done < <(find "$dir" \( -name vendor -o -name node_modules -o -name .git -o -name uploads -o -name cache \) -prune -o \
                -type f -size -1024k \( -name '*.php' -o -name '*.inc' -o -name '*.ini' -o -name '*.env' -o -name '.env*' -o -name '*.yml' \
                -o -name '*.yaml' -o -name '*.json' -o -name '*.conf' -o -name '*.cfg' -o -name '*.py' -o -name '*.js' \) -print0 2>/dev/null)
    grep -rnE --include='*.php' --include='*.inc' --include='*.ini' --include='.env*' --include='*.env' --include='*.yml' --include='*.yaml' \
        --include='*.json' --include='*.conf' --include='*.cfg' --exclude-dir=vendor --exclude-dir=node_modules --exclude-dir=.git \
        "${key}.*(['\"=/]${od}(['\"?[:space:]]|\$))" "$dir" 2>/dev/null | head -n 5 | sed "s#^${dir}/#left #; s#:\\([0-9]*\\):.*#:\\1#"
    return 0
}

_app_clone_custom() {   # <src> <name> <domain> <env label> <with db>
    local src="$1" name="$2" domain="$3" env_label="$4" with_db="$5"
    local php_ver docroot repo branch entry
    php_ver=$(app_get "$src" php); docroot=$(app_get "$src" docroot)
    repo=$(app_get "$src" repository); branch=$(app_get "$src" branch)
    entry=$(app_php_entry "$src")
    local -a dbs=()
    mapfile -t dbs < <(vault_read apps.json | jq -r --arg a "$src" '(.[$a].databases // [])[] | "\(.engine // "mariadb")\t\(.name)"' 2>/dev/null || true)

    local create_args=(--custom --user="$name" --domain="$domain" --php="$php_ver" --env="$env_label" --docroot="${docroot:-/}" --no-db --php-entry="${entry:-off}")
    if [[ -n "$repo" && "$(app_get "$src" git_public)" != "true" ]]; then
        create_args+=(--repository="$repo" --branch="$branch")
    elif [[ -n "$repo" ]]; then
        create_args+=(--repository="$repo" --branch="$branch" --public)
    else
        create_args+=(--repository=)   # SFTP only, like its source: nothing asked
    fi
    info "Cloning '${src}' → '${name}' (${domain}): a custom app — its files, $(( ${#dbs[@]} )) database(s)..."
    app_create "${create_args[@]}"
    app_set "$name" cloned_from "$src"
    # A WordPress network in folders stays one (cipi wp <app> multisite).
    if [[ -n "$(app_get "$src" wp_multisite)" ]]; then
        app_set "$name" wp_multisite "$(app_get "$src" wp_multisite)"
        _create_nginx_vhost "$name" "$domain" "$php_ver"
        reload_nginx || true
    fi

    # The files: read as the source's user, written as the clone's — root
    # walks neither tree, and a link in the source stays a link.
    step "Copying htdocs ${src} → ${name}..."
    if app_as "$src" tar -C "/home/${src}/htdocs" -cf - . 2>/dev/null \
        | app_as "$name" tar -C "/home/${name}/htdocs" -xpf - --no-same-owner 2>/dev/null; then
        success "Files copied ($(du -sh "/home/${name}/htdocs" 2>/dev/null | cut -f1))"
    else
        warn "The copy of htdocs did not finish — check /home/${name}/htdocs"
    fi

    # The databases: one of the clone's own for each one of the source's.
    # shellcheck source=/dev/null
    declare -f db_create_database >/dev/null 2>&1 || source "${CIPI_LIB}/db.sh"
    local row eng old new olduser pass i=0 refs auth_note=()
    for row in ${dbs[@]+"${dbs[@]}"}; do
        eng="${row%%$'\t'*}"; old="${row#*$'\t'}"; i=$((i + 1))
        new="$name"; [[ $i -gt 1 ]] && new="${name}${i}"
        while db_database_exists "$eng" "$new" 2>/dev/null; do new="${new}x"; done
        olduser=$(_db_meta_user "$eng" "$old"); [[ -n "$olduser" ]] || olduser="$old"
        pass=$(generate_password 40)
        step "Database ${old} → ${new} ($(db_engine_label "$eng"))..."
        if ! db_create_database "$eng" "$new" "$new" "$pass"; then
            warn "Could not create '${new}' — the clone has no copy of '${old}'"; continue
        fi
        _db_meta_set "$eng" "$new" "$new"
        _db_link_set "$name" "$eng" "$new"
        if db_user_auth_copy "$eng" "$olduser" "$new"; then
            auth_note+=("${new}: user ${new}, the password of ${olduser}")
        else
            auth_note+=("${new}: user ${new}, password ${pass} — a new one: set it in the clone's files")
        fi
        if [[ "$with_db" == "true" ]]; then
            local dump; dump="/var/log/cipi/backups/${eng}_${old}_clone_$(date +%Y%m%d_%H%M%S).sql.gz"
            mkdir -p /var/log/cipi/backups
            if db_dump_database "$eng" "$old" "$dump" && db_restore_database "$eng" "$new" "$dump"; then
                success "Data of ${old} copied"
            else
                warn "The data of ${old} could not be copied — '${new}' is empty"
            fi
            rm -f "$dump"
        fi
        refs=$(app_call "$name" "_app_clone_db_refs" _app_clone_db_refs "/home/${name}/htdocs" "$old" "$new" "$olduser" "$new" || true)
        if grep -q '^changed ' <<< "$refs"; then
            success "Pointed at ${new}: $(grep '^changed ' <<< "$refs" | sed 's/^changed //' | paste -sd, - | sed 's/,/, /g')"
        else
            warn "No file of the copy names '${old}' on a database line: if the app reads its settings from elsewhere, point them at '${new}'"
        fi
        if grep -q '^left ' <<< "$refs"; then
            warn "Still naming '${old}' (check, the clone must not write there): $(grep '^left ' <<< "$refs" | sed 's/^left //' | paste -sd, - | sed 's/,/, /g')"
        fi
    done

    # WordPress keeps its address in its database: with wp-cli on the server
    # (cipi package install wp-cli) the copy answers on the clone's domain.
    local wpdir=""
    for wpdir in "/home/${name}/htdocs/${docroot}" "/home/${name}/htdocs"; do
        [[ -f "${wpdir%/}/wp-config.php" ]] && break
        wpdir=""
    done
    if [[ -n "$wpdir" && "$with_db" == "true" && ${#dbs[@]} -gt 0 ]]; then
        local from_host to_host; from_host=$(domain_url_host "$(app_get "$src" domain)"); to_host=$(domain_url_host "$domain")
        if command -v wp >/dev/null 2>&1 && app_as "$name" wp --path="${wpdir%/}" search-replace "//${from_host}" "//${to_host}" --all-tables --skip-columns=guid --quiet >/dev/null 2>&1; then
            success "WordPress: //${from_host} → //${to_host} in the database"
        else
            info "WordPress keeps its address in the database: as ${name}, wp search-replace '//${from_host}' '//${to_host}' --all-tables --skip-columns=guid"
        fi
    fi

    local lim; lim=$(vault_read apps.json | jq -c --arg a "$src" '.[$a].limits // empty')
    [[ -n "$lim" && "$lim" != "null" ]] && app_set_json "$name" limits "$lim"
    log_action "APP CLONE (custom): $src → $name domain=$domain dbs=${#dbs[@]}"
    if (( ${#auth_note[@]} )); then
        echo -e "  ${BOLD}Databases${NC}"
        printf '    %s\n' "${auth_note[@]}"
    fi
    success "Cloned '${src}' → '${name}'$([[ -n "$repo" ]] && echo ". Deploy when ready: cipi deploy ${name}")"
}

# Recreate the provider webhook (optionally rotate CIPI_WEBHOOK_TOKEN).
# Usage: cipi app webhook recreate <app> [--rotate-secret]
app_webhook_recreate() {
    local app="${1:-}"; shift || true
    [[ -z "$app" ]] && { error "Usage: cipi app webhook recreate <app> [--rotate-secret]"; exit 1; }
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    source "${CIPI_LIB}/git.sh"
    git_recreate_webhook "$app" "$@" || exit 1
}

# Restore home / .ssh / .env / storage / logs ownership and modes, and make
# sure nginx, supervisor and the PHP pool use /var/log/cipi-apps/<app> for the
# logs root writes (lib/app-logs.sh — what migration 5.9.0 does for every app;
# this is the way to run it again after a step it had to leave alone).
# Usage: cipi app fix-permissions [app]
app_fix_permissions() {
    local app="${1:-}"
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/app-logs.sh"
    if [[ -n "$app" ]]; then
        app_exists "$app" || { error "App '${app}' not found"; exit 1; }
        step "Restoring permissions for ${app}..."
        ensure_app_permissions "$app"
        app_logs_relocate "$app"
        log_action "APP PERMISSIONS RESTORED: ${app}"
        success "Permissions restored for ${app}"
        return 0
    fi

    # Cipi's shared logrotate rules, with apps or without: a log directly in
    # /var/log needs a "su" line (logrotate_cipi_su in common.sh). This is the
    # command `cipi pending` names for a rule logrotate refuses.
    local lr_fixed lr_line
    lr_fixed=$(logrotate_cipi_su | paste -sd' ' - || true)
    if [[ -n "$lr_fixed" ]]; then info "logrotate: \"su root adm\" added to ${lr_fixed}"; fi
    # A log Ubuntu's rules name too (rsyslog's auth.log, ufw's ufw.log, #640):
    # an upgrade of rsyslog or ufw that brings the name back is undone here.
    while IFS= read -r lr_line; do
        [[ -n "$lr_line" ]] && info "logrotate: ${lr_line}"
    done < <(logrotate_distro_dedupe 2>/dev/null || true)

    if [[ ! -f "${CIPI_CONFIG}/apps.json" ]]; then
        info "No apps"
        return 0
    fi
    local apps; apps=$(vault_read apps.json | jq -r 'keys[]')
    if [[ -z "$apps" ]]; then
        info "No apps"
        return 0
    fi

    echo -e "\n${BOLD}App permissions${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    local n=0
    while IFS= read -r app; do
        [[ -z "$app" ]] && continue
        step "${app}..."
        ensure_app_permissions "$app"
        success "${app}"
        n=$((n + 1))
    done <<< "$apps"
    app_logs_relocate
    # shellcheck disable=SC2086
    app_logrotate_all $apps || true
    local lr_err
    if ! lr_err=$(logrotate_cipi_check); then
        warn "logrotate reports a problem with Cipi's rules:"
        printf '%s\n' "$lr_err" | sed 's/^/    /'
    fi
    log_action "APP PERMISSIONS RESTORED: all apps (${n})"
    success "Permissions restored for ${n} app(s)"
}

# ── ROUTERS ───────────────────────────────────────────────────

app_command() {
    local sub="${1:-}"; shift||true
    case "$sub" in
        create)  app_create "$@" ;;
        list|ls) app_list ;;
        show)    app_show "$@" ;;
        edit)    app_edit "$@" ;;
        delete)  app_delete "$@" ;;
        convert) app_convert "$@" ;;
        clone)   app_clone "$@" ;;
        status)
            # shellcheck source=/dev/null
            source "${CIPI_LIB}/app-status.sh"
            app_status_cmd "$@" ;;
        reverb)  app_reverb "$@" ;;
        limits)  app_limits "$@" ;;
        jit)     app_jit "$@" ;;
        sbom)
            # shellcheck source=/dev/null
            source "${CIPI_LIB}/sbom.sh"
            app_sbom "$@" ;;
        env)     app_env "$@" ;;
        webhook)
            # show, auto and rotate work for every type of app, with or
            # without a provider token (lib/server-domain.sh).
            case "${1:-}" in
                recreate) shift; app_webhook_recreate "$@" ;;
                show|status|auto|rotate)
                    local wsub="$1"; shift
                    # shellcheck source=/dev/null
                    source "${CIPI_LIB}/server-domain.sh"
                    case "$wsub" in
                        show|status) app_webhook_show "$@" ;;
                        auto)        app_webhook_auto_set "$@" ;;
                        rotate)      app_webhook_rotate "$@" ;;
                    esac ;;
                *)
                    error "Usage: cipi app webhook show <app> [--json] | auto <app> on|off | rotate <app> | recreate <app> [--rotate-secret]"
                    exit 1 ;;
            esac
            ;;
        # The preview of a branch, under the server's domain (lib/preview.sh):
        # cipi app feature-branch <app> <branch> is cipi preview create.
        feature-branch|preview)
            # shellcheck source=/dev/null
            source "${CIPI_LIB}/preview.sh"
            preview_from_app "$@"
            ;;
        logs)
            if [[ "${1:-}" == "read" ]]; then
                shift
                app_logs_read "$@"
            else
                app_logs "$@"
            fi
            ;;
        tinker)  app_tinker "$@" ;;
        artisan) app_artisan "$@" ;;
        run)     app_run "$@" ;;
        deploy-config) app_deploy_config "$@" ;;
        # The key the repository is read with, and a new one (lib/deploy-key.sh).
        deploy-key)
            # shellcheck source=/dev/null
            source "${CIPI_LIB}/deploy-key.sh"
            app_deploy_key_cmd "$@" ;;
        suspend)   app_suspend "$@" ;;
        unsuspend) app_unsuspend "$@" ;;
        reset-password)    app_reset_password "$@" ;;
        reset-db-password) app_reset_db_password "$@" ;;
        fix-permissions|fixperms) app_fix_permissions "$@" ;;
        *)
            # The app first, the action after it: cipi app <app> deploy-key [--regenerate].
            if [[ "${1:-}" == "deploy-key" && -n "$sub" && "$sub" != -* ]] && app_exists "$sub"; then
                shift
                # shellcheck source=/dev/null
                source "${CIPI_LIB}/deploy-key.sh"
                app_deploy_key_cmd "$sub" "$@"
                return
            fi
            error "Unknown: $sub"; echo "Use: create list show edit delete convert clone feature-branch reverb limits jit sbom env webhook logs tinker artisan run deploy-config deploy-key suspend unsuspend reset-password reset-db-password fix-permissions"; echo "      deploy-key <app> [--json] [--raw] | deploy-key <app> --regenerate [--yes] [--json]"; echo "      webhook show <app> [--json] | auto <app> on|off | rotate <app> | recreate <app> [--rotate-secret]"; echo "      feature-branch <app> <branch> [--db=empty|copy|none] [--delete]  (the preview of a branch: cipi preview)"; echo "      logs read <app> [--type=T] [--page=N] [--per-page=N]  (API snapshot)"; echo "      run --commands [--json]  (list whitelisted binaries)"; exit 1 ;;
    esac
}

alias_command() {
    local sub="${1:-}"; shift||true
    case "$sub" in
        add)    alias_add "$@" ;;
        remove) alias_remove "$@" ;;
        list)   alias_list "$@" ;;
        *) error "Unknown: $sub"; echo "Use: add remove list"; exit 1 ;;
    esac
}

www_command() {
    local sub="${1:-}"; shift||true
    case "$sub" in
        add)            www_add "$@" ;;
        force-to-root)  www_force_to_root "$@" ;;
        force-from-root) www_force_from_root "$@" ;;
        clear)          www_clear "$@" ;;
        status)         www_status "$@" ;;
        *) error "Unknown: $sub"; echo "Use: add force-to-root force-from-root clear status"; exit 1 ;;
    esac
}

auth_command() {
    local sub="${1:-}"; shift||true
    case "$sub" in
        create) auth_create "$@" ;;
        edit)   auth_edit "$@" ;;
        show)   auth_show "$@" ;;
        delete) auth_delete "$@" ;;
        *) error "Unknown: $sub"; echo "Use: create edit show delete"; exit 1 ;;
    esac
}
