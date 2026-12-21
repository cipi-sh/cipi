#!/bin/bash
#############################################
# Cipi — Security Scanner: each app tested as an attacker would, and as only its host can
#
#   cipi secscan [list] [--json]
#   cipi secscan <app> on [--profile=standard] [--schedule=weekly|daily|monthly|off] [--at=HH:MM] [--day=mon|…|1..28]
#                         [--notify=issues|always|off] [--min-severity=low] [--engines=all|standard|none]
#   cipi secscan <app> off [--purge]
#   cipi secscan <app> set profile=deep schedule=daily at=03:30 notify=always min_severity=high
#   cipi secscan <app> scan [--profile=quick|standard|deep|pentest] [--notify] [--yes] [--json]
#   cipi secscan <app> [status] [--json]
#   cipi secscan <app> issues [--status=active|open|ack|fixed|false_positive|all] [--severity=] [--json]
#   cipi secscan <app> issue <code> [ack|fixed|false-positive|reopen] [--note='…'] [--json]
#   cipi secscan <app> report [<id>|latest] [--format=text|json|md|html]
#   cipi secscan <app> reports [--json]
#   cipi secscan <app> errors [--status=…] [--json]      the app's own errors, read from its logs
#   cipi secscan tools [status|install|update] [--engines=all|standard] [--json]
#   cipi secscan wpscan-token [--clear]        (the token on standard input)
#
# On or off for each app on its own. A scan is Cipi's own checks — over HTTP
# as a visitor, and from the inside as the host: the app's settings, its PHP,
# its files, chosen by the type of the app (Laravel, Symfony, WordPress, PHP,
# Node, Rust, Go) — plus the engines `cipi package` installs, by profile:
#   quick     Cipi's own checks only: seconds
#   standard  + Trivy (dependencies), Gitleaks (secrets in the code), Nuclei
#             (templates of misconfigurations and exposures), WPScan on
#             WordPress: minutes
#   deep      + Nikto and Semgrep (the code, read for dangerous patterns);
#             Nuclei with its templates of known vulnerabilities and default
#             logins too
#   pentest   + OWASP ZAP's spider and active scan. It follows the app's
#             links and submits its forms: asked for by hand, with --yes,
#             never on a schedule.
# Cipi's own checks only read (GET, HEAD, OPTIONS, TRACE). The engines send
# what their rules say — Nuclei's templates include POSTs to known addresses —
# without the ones marked intrusive, denial of service or brute force, and
# without any out-of-band server of a third party (nuclei -ni).
#
# What a scan can reach: this server. Cipi's own requests go to 127.0.0.1
# with the app's domain as Host and SNI; the engines run as an unprivileged
# user of their own, in a namespace where the app's domains are 127.0.0.1
# (lib/cipi-secscan-net.sh). There is no option that names another target.
#
# Every finding lands in one register per app, with a code (SHOP-12) and a
# state — open, ack, fixed, false_positive — that outlives the scans: what is
# no longer found becomes fixed, what was fixed and comes back is open again.
# Reports are JSON (/var/lib/cipi/secscan/<app>/reports), and the same report
# as text, Markdown or a page of HTML that prints to PDF.
#
# The same register holds the app's own errors (errors=on, the default): every
# five minutes Cipi reads what the app's logs say since last time — Laravel's,
# Symfony's, WordPress' debug.log, nginx's error log with PHP's fatal errors
# and the 502s, the process log of a Node, Rust or Go app. One issue per
# error, however many times it happens; a notification when an error is new,
# or back after a week without it. Nothing is installed in the app, and the
# errors are not part of the security grade.
#
# `cipi scan` is something else: the nightly malware scan of the uploads and
# the integrity of the release's files.
#############################################

[[ -z "${SECSCAN_DIR:-}" ]]       && readonly SECSCAN_DIR="/var/lib/cipi/secscan"
[[ -z "${SECSCAN_PY:-}" ]]        && readonly SECSCAN_PY="${CIPI_LIB:-/opt/cipi/lib}/cipi-secscan.py"
[[ -z "${SECSCAN_NET:-}" ]]       && readonly SECSCAN_NET="${CIPI_LIB:-/opt/cipi/lib}/cipi-secscan-net.sh"
[[ -z "${SECSCAN_CRON:-}" ]]      && readonly SECSCAN_CRON="/etc/cron.d/cipi-secscan"
[[ -z "${SECSCAN_USER:-}" ]]      && readonly SECSCAN_USER="cipi-secscan"
[[ -z "${SECSCAN_HOME_ROOT:-}" ]] && readonly SECSCAN_HOME_ROOT="/home"
[[ -z "${SECSCAN_CONNECT:-}" ]]   && readonly SECSCAN_CONNECT="127.0.0.1"
[[ -z "${SECSCAN_HTTP_PORT:-}" ]] && readonly SECSCAN_HTTP_PORT="80"
[[ -z "${SECSCAN_HTTPS_PORT:-}" ]] && readonly SECSCAN_HTTPS_PORT="443"
[[ -z "${SECSCAN_LOG_ROOT:-}" ]]  && readonly SECSCAN_LOG_ROOT="/var/log/cipi-apps"
# How the engines are run: "users" (each as the user it should be), or "direct" for the tests.
[[ -z "${SECSCAN_RUNAS:-}" ]]     && readonly SECSCAN_RUNAS="users"

_ss_py() { python3 -I "$SECSCAN_PY" "$@"; }
_ss_app_ok() { [[ "${1:-}" =~ ^[a-z][a-z0-9]{2,31}$ ]]; }
_ss_need_app() { _ss_app_ok "${1:-}" && app_exists "$1" || { error "App '${1:-}' not found"; exit 1; }; }
_ss_dir() { echo "${SECSCAN_DIR}/$1"; }
_ss_home() { echo "${SECSCAN_DIR}/.home"; }
_ss_state() { vault_read apps.json 2>/dev/null | jq -c --arg a "$1" '.[$a].secscan // {}' 2>/dev/null || echo '{}'; }
secscan_enabled() { [[ "$(_ss_state "$1" | jq -r '.enabled // false')" == true ]]; }
_ss_save() {   # <app> <jq filter over the app's secscan object> [args]
    local app="$1" f="$2" store new; shift 2
    store=$(vault_read apps.json)
    new=$(jq -c --arg a "$app" "$@" ".[\$a].secscan = ((.[\$a].secscan // {}) | ${f})" <<< "$store") || return 1
    [[ -n "$new" ]] && printf '%s\n' "$new" | vault_write apps.json
}
_ss_is_json() { [[ " $* " == *" --json "* ]]; }
_ss_need_on() { secscan_enabled "$1" || { error "The Security Scanner is off for '${1}': cipi secscan ${1} on"; exit 1; }; }

# ── The engines ──────────────────────────────────────────────
# id|command|package|least profile|only for
_ss_engines() {
    printf '%s\n' \
        "trivy|trivy|sec-trivy|standard|" \
        "gitleaks|gitleaks|sec-gitleaks|standard|" \
        "nuclei|nuclei|sec-nuclei|standard|" \
        "wpscan|wpscan|sec-wpscan|standard|wordpress" \
        "wp|wp|wp-cli|quick|wordpress" \
        "nikto|nikto|sec-nikto|deep|" \
        "semgrep|semgrep|sec-semgrep|deep|" \
        "zap|zap.sh|sec-zap|pentest|" \
        "composer|composer||standard|php"
}
_ss_engine_paths() {   # → {"trivy": "/usr/bin/trivy", "zap": null, …}
    local out='{}' id cmd pkg least only path
    while IFS='|' read -r id cmd pkg least only; do
        path=$(command -v "$cmd" 2>/dev/null || true)
        out=$(jq -c --arg k "$id" --arg p "$path" '.[$k] = (if $p == "" then null else $p end)' <<< "$out")
    done < <(_ss_engines)
    printf '%s\n' "$out"
}
_ss_has_wordpress() {   # is there a WordPress app with the scanner on (or the one being turned on)?
    [[ "${1:-}" == wordpress ]] && return 0
    local a
    while IFS= read -r a; do [[ "$(app_kind "$a" 2>/dev/null)" == wordpress ]] && return 0; done \
        < <(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.secscan.enabled // false) == true) | .key' 2>/dev/null || true)
    return 1
}
_ss_packages() {   # <all|standard> [kind] → the packages of that set
    local set="${1:-all}" kind="${2:-}" id cmd pkg least only
    while IFS='|' read -r id cmd pkg least only; do
        [[ -n "$pkg" ]] || continue
        [[ "$only" == wordpress ]] && ! _ss_has_wordpress "$kind" && continue
        [[ "$set" == standard && "$least" != standard && "$least" != quick ]] && continue
        echo "$pkg"
    done < <(_ss_engines)
}

_ss_user_ensure() {
    mkdir -p "$SECSCAN_DIR" "${SECSCAN_DIR}/.work" && chmod 711 "$SECSCAN_DIR" "${SECSCAN_DIR}/.work" || return 1
    [[ "$SECSCAN_RUNAS" == direct ]] && { mkdir -p "$(_ss_home)"; return 0; }
    if ! id "$SECSCAN_USER" >/dev/null 2>&1; then
        useradd --system --home-dir "$(_ss_home)" --no-create-home --shell /usr/sbin/nologin "$SECSCAN_USER" 2>/dev/null \
            || { error "Could not create the user ${SECSCAN_USER}"; return 1; }
    fi
    mkdir -p "$(_ss_home)" && chown "$SECSCAN_USER" "$(_ss_home)" && chmod 700 "$(_ss_home)"
}

_ss_as_scan() {   # run a command as the scanner's user, in its home
    if [[ "$SECSCAN_RUNAS" == direct ]]; then env HOME="$(_ss_home)" "$@"; else runuser -u "$SECSCAN_USER" -- env HOME="$(_ss_home)" PATH="/usr/local/bin:/usr/bin:/bin" "$@"; fi
}

secscan_tools_json() {
    local rows='[]' id cmd pkg least only path
    while IFS='|' read -r id cmd pkg least only; do
        path=$(command -v "$cmd" 2>/dev/null || true)
        rows=$(jq -c --arg id "$id" --arg c "$cmd" --arg pk "$pkg" --arg l "$least" --arg o "$only" --arg p "$path" \
            '. + [{id: $id, command: $c, package: (if $pk == "" then null else $pk end), profile: $l, only: (if $o == "" then null else $o end), installed: ($p != ""), path: (if $p == "" then null else $p end)}]' <<< "$rows")
    done < <(_ss_engines)
    jq -n --argjson e "$rows" --argjson t "$([[ -d "$(_ss_home)/nuclei-templates/http" ]] && echo true || echo false)" \
        --argjson w "$([[ -s "$(_ss_home)/.wpscan/scan.yml" ]] && echo true || echo false)" \
        '{engines: $e, nuclei_templates: $t, wpscan_token: $w, profiles: ["quick", "standard", "deep", "pentest"]}'
}

_ss_tools_update() {   # what the engines read: Nuclei's templates, WPScan's database
    _ss_user_ensure || return 1
    local did=0
    if command -v nuclei >/dev/null 2>&1; then
        step "Nuclei's templates..."
        # Not -duc: with it nuclei skips the update it is asked for.
        _ss_as_scan nuclei -silent -nc -ut -ud "$(_ss_home)/nuclei-templates" >/dev/null 2>&1 || true
        if [[ -d "$(_ss_home)/nuclei-templates/http" ]]; then did=1; else warn "Nuclei's templates could not be downloaded (github.com): Nuclei waits for them — cipi secscan tools update"; fi
    fi
    if command -v wpscan >/dev/null 2>&1; then
        step "WPScan's database..."
        if _ss_as_scan wpscan --update --no-banner >/dev/null 2>&1; then did=1; else warn "WPScan's database could not be updated"; fi
    fi
    return 0
}

# The engines are what `cipi secscan tools install` and `cipi secscan <app> on --engines=…`
# ask for by name: that is the yes `cipi package install` wants. 6.0.0 did not pass it, and
# from the panel — no terminal to answer — every engine was refused ("pass --yes").
_ss_pkg_install() { ( source "${CIPI_LIB}/package.sh"; package_command install "$1" --yes ); }
_ss_kind_label() { case "${1:-}" in laravel) echo Laravel ;; custom) echo PHP ;; wordpress) echo WordPress ;; symfony) echo Symfony ;; node) echo Node.js ;; laravel-rust) echo Rust ;; laravel-go) echo Go ;; *) echo "${1:-app}" ;; esac; }

_ss_tools_install() {   # <all|standard> [kind]
    local set="${1:-all}" kind="${2:-}" pkg n=0 failed="" list
    [[ -f "${CIPI_LIB}/package.sh" ]] || { error "cipi package is not there"; return 1; }
    list=$(_ss_packages "$set" "$kind" | paste -sd' ' -)
    [[ -n "$list" ]] || return 0
    # In a terminal, asked once for all of them (each package then says where it comes from);
    # with --yes, or from the panel, the command itself is the yes.
    if [[ -t 0 && "${ARG_yes:-}" != true ]]; then
        echo -e "  ${DIM}Packages: ${list} — each from its own upstream, checked against its checksum${NC}"
        confirm "Install the engines?" || { info "The engines are not installed: cipi secscan tools install"; return 0; }
    fi
    while IFS= read -r pkg; do
        [[ -n "$pkg" ]] || continue
        # Each in a shell of its own: one that cannot be installed does not stop the others.
        if _ss_pkg_install "$pkg"; then n=$((n + 1)); else failed+=" ${pkg}"; fi
    done < <(_ss_packages "$set" "$kind")
    _ss_tools_update || true
    [[ -z "$failed" ]] || { warn "Not installed:${failed} — cipi package install <name> says why; the scanner goes on without"; }
    return 0
}

_ss_tools() {
    local act="${1:-status}"; [[ "$act" == --json ]] && act=status || shift || true
    case "$act" in
        status)
            if _ss_is_json "$@" || [[ "${1:-}" == --json || "${ARG_json:-}" == true ]]; then secscan_tools_json; return 0; fi
            echo -e "\n${BOLD}Security Scanner — engines${NC}"
            secscan_tools_json | jq -r '.engines[] | [.id, (if .installed then "installed" else "missing" end), .profile, (.package // "(comes with Cipi)"), (.only // "")] | @tsv' \
                | while IFS=$'\t' read -r id st prof pkg only; do printf "  %-9s %-10s from %-9s %s%s\n" "$id" "$st" "$prof" "$pkg" "${only:+  (${only} apps)}"; done
            echo -e "\n  ${DIM}Cipi's own checks need none of them. Install: cipi secscan tools install [--engines=standard]${NC}\n" ;;
        install)
            unset ARG_engines 2>/dev/null || true; parse_args "$@"
            local set="${ARG_engines:-all}"
            [[ "$set" == all || "$set" == standard ]] || { error "--engines is all or standard"; exit 1; }
            _ss_user_ensure || exit 1
            _ss_tools_install "$set"
            log_action "SECSCAN: engines installed (${set})"
            success "Engines: $(secscan_tools_json | jq -r '[.engines[] | select(.installed) | .id] | join(", ")')" ;;
        update) _ss_tools_update; success "The engines' templates and databases are up to date" ;;
        *) error "Use: cipi secscan tools status|install|update"; exit 1 ;;
    esac
}

_ss_wpscan_token() {
    unset ARG_clear 2>/dev/null || true; parse_args "$@"
    _ss_user_ensure || exit 1
    local f; f="$(_ss_home)/.wpscan/scan.yml"
    if [[ "${ARG_clear:-}" == true ]]; then rm -f "$f"; success "WPScan's API token is removed"; return 0; fi
    local t=""
    if [[ -t 0 ]]; then read -r -s -p "WPScan API token (wpscan.com): " t; echo ""; else IFS= read -r t || true; fi
    [[ "$t" =~ ^[A-Za-z0-9]{20,100}$ ]] || { error "That is not a WPScan API token (letters and digits)"; exit 1; }
    mkdir -p "$(dirname "$f")" && ( umask 077; printf 'cli_options:\n  api_token: "%s"\n' "$t" > "$f" ) || { error "Could not save it"; exit 1; }
    [[ "$SECSCAN_RUNAS" == direct ]] || chown -R "$SECSCAN_USER" "$(dirname "$f")"
    log_action "SECSCAN: WPScan API token set"
    success "WPScan now lists the known vulnerabilities of WordPress, plugins and themes"
}

# ── Schedule ─────────────────────────────────────────────────
_ss_hash() { printf '%s' "$1" | cksum | cut -d' ' -f1; }
_ss_cron_line() {   # <app> → its cron fields, or nothing
    local app="$1" st every at day h m hh
    st=$(_ss_state "$app")
    [[ "$(jq -r '.enabled // false' <<< "$st")" == true ]] || return 0
    every=$(jq -r '.schedule // "weekly"' <<< "$st"); [[ "$every" == off ]] && return 0
    h=$(_ss_hash "$app")
    at=$(jq -r '.at // ""' <<< "$st"); day=$(jq -r '.day // ""' <<< "$st")
    if [[ "$at" =~ ^([01][0-9]|2[0-3]):([0-5][0-9])$ ]]; then hh=$((10#${BASH_REMATCH[1]})); m=$((10#${BASH_REMATCH[2]})); else m=$(( h % 60 )); hh=$(( 1 + (h / 60) % 4 )); fi
    case "$every" in
        daily)   echo "${m} ${hh} * * *" ;;
        weekly)  [[ "$day" =~ ^[0-6]$ ]] || day=$(( (h / 240) % 7 )); echo "${m} ${hh} * * ${day}" ;;
        monthly) [[ "$day" =~ ^([1-9]|1[0-9]|2[0-8])$ ]] || day=$(( 1 + (h / 240) % 28 )); echo "${m} ${hh} ${day} * *" ;;
    esac
}
_ss_cron_sync() {
    local a f n=0 body=""
    while IFS= read -r a; do
        _ss_app_ok "$a" || continue
        n=$((n + 1))
        f=$(_ss_cron_line "$a"); [[ -n "$f" ]] || continue
        body+="${f} root /usr/local/bin/cipi secscan ${a} scan --scheduled >/dev/null 2>&1"$'\n'
    done < <(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.secscan.enabled // false) == true) | .key' 2>/dev/null || true)
    if (( n > 0 )); then
        local errs; errs=$(vault_read apps.json 2>/dev/null | jq '[.[] | select((.secscan.enabled // false) == true and (.secscan.errors // "on") != "off")] | length' 2>/dev/null || echo 0)
        { echo "# Cipi — Security Scanner (cipi secscan): each app's scan at its own time; the apps' errors from their logs; what the engines read, once a week."
          printf '%s' "$body"
          (( errs > 0 )) && echo "*/5 * * * * root /usr/local/bin/cipi secscan collect-errors >/dev/null 2>&1"
          echo "41 0 * * 0 root /usr/local/bin/cipi secscan tools update >/dev/null 2>&1"; } > "$SECSCAN_CRON"
        chmod 644 "$SECSCAN_CRON"
    else
        rm -f "$SECSCAN_CRON"
    fi
}

_ss_day_value() {   # <schedule> <day as given> → cron's value, or fails
    local every="$1" d; d=$(printf '%s' "${2:-}" | tr '[:upper:]' '[:lower:]')
    [[ -z "$d" ]] && { echo ""; return 0; }
    case "$every" in
        weekly)  case "$d" in sun*|0|7) echo 0 ;; mon*|1) echo 1 ;; tue*|2) echo 2 ;; wed*|3) echo 3 ;; thu*|4) echo 4 ;; fri*|5) echo 5 ;; sat*|6) echo 6 ;; *) return 1 ;; esac ;;
        monthly) [[ "$d" =~ ^([1-9]|1[0-9]|2[0-8])$ ]] && echo "$d" || return 1 ;;
        *) echo "" ;;
    esac
}

# Settings, checked and saved: profile, schedule, at, day, notify, min_severity.
_ss_apply_settings() {   # <app> — reads ARG_profile ARG_schedule ARG_at ARG_day ARG_notify ARG_min_severity ARG_errors
    local app="$1" st p s at day n ms er
    st=$(_ss_state "$app")
    p="${ARG_profile:-$(jq -r '.profile // "standard"' <<< "$st")}"
    s="${ARG_schedule:-$(jq -r '.schedule // "weekly"' <<< "$st")}"
    at="${ARG_at-$(jq -r '.at // ""' <<< "$st")}"
    n="${ARG_notify:-$(jq -r '.notify // "issues"' <<< "$st")}"
    ms="${ARG_min_severity:-$(jq -r '.min_severity // "low"' <<< "$st")}"
    er="${ARG_errors:-$(jq -r '.errors // "on"' <<< "$st")}"
    case "$er" in on|off) ;; *) error "--errors is on or off"; return 1 ;; esac
    case "$p" in quick|standard|deep) ;; pentest) error "pentest is run by hand (cipi secscan ${app} scan --profile=pentest --yes): it submits the app's forms, so it is not a profile to schedule"; return 1 ;; *) error "--profile is quick, standard or deep"; return 1 ;; esac
    case "$s" in daily|weekly|monthly|off) ;; *) error "--schedule is daily, weekly, monthly or off"; return 1 ;; esac
    [[ -z "$at" || "$at" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || { error "--at is a time: 03:30"; return 1; }
    case "$n" in issues|always|off) ;; *) error "--notify is issues (when something new is found), always or off"; return 1 ;; esac
    case "$ms" in low|medium|high|critical) ;; *) error "--min-severity is low, medium, high or critical"; return 1 ;; esac
    if [[ -n "${ARG_day+x}" ]]; then day=$(_ss_day_value "$s" "${ARG_day}") || { error "--day is a weekday (mon…sun) for a weekly scan, 1 to 28 for a monthly one"; return 1; }
    else day=$(jq -r '.day // ""' <<< "$st"); [[ "${ARG_schedule:-}" != "" && "${ARG_schedule}" != "$(jq -r '.schedule // "weekly"' <<< "$st")" ]] && day=""; fi
    _ss_save "$app" '. + {profile: $p, schedule: $s, notify: $n, min_severity: $ms, errors: $er} | (if $at == "" then del(.at) else .at = $at end) | (if $d == "" then del(.day) else .day = ($d | tonumber) end)' \
        --arg p "$p" --arg s "$s" --arg at "$at" --arg n "$n" --arg ms "$ms" --arg d "$day" --arg er "$er"
}

_ss_when() {   # <app> → "weekly, Monday 03:17" …
    local f; f=$(_ss_cron_line "$1"); [[ -n "$f" ]] || { echo "not scheduled"; return 0; }
    local m h dom mon dow; read -r m h dom mon dow <<< "$f"
    local t; t=$(printf '%02d:%02d' "$h" "$m")
    if [[ "$dow" != "*" ]]; then local names=(Sunday Monday Tuesday Wednesday Thursday Friday Saturday); echo "weekly, ${names[$dow]} ${t}"
    elif [[ "$dom" != "*" ]]; then echo "monthly, day ${dom} at ${t}"
    else echo "daily at ${t}"; fi
}

_ss_on() {
    local app="$1"; shift
    unset ARG_profile ARG_schedule ARG_at ARG_day ARG_notify ARG_min_severity ARG_engines ARG_errors 2>/dev/null || true; parse_args "$@"
    local engines="${ARG_engines:-all}" was kind
    case "$engines" in all|standard|none) ;; *) error "--engines is all, standard or none"; exit 1 ;; esac
    command -v python3 >/dev/null 2>&1 || { error "python3 is not installed"; exit 1; }
    was=$(_ss_state "$app" | jq -r '.enabled // false'); kind=$(app_kind "$app")
    _ss_apply_settings "$app" || exit 1
    _ss_save "$app" '.enabled = true | .since = (.since // $t)' --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" || { error "Could not save"; exit 1; }
    _ss_user_ensure || exit 1
    mkdir -p "$(_ss_dir "$app")/reports" && chmod 700 "$(_ss_dir "$app")"
    _ss_cron_sync
    # Its logs are read from here on: what they hold already is not today's news.
    [[ "$(_ss_state "$app" | jq -r '.errors // "on"')" == off ]] || secscan_collect_errors "$app" >/dev/null 2>&1 || true
    log_action "SECSCAN: ${app} on ($(_ss_state "$app" | jq -r '"\(.profile), \(.schedule)"'))"
    if [[ "$engines" != none ]]; then
        info "Installing the engines (${engines}) — the first time takes a few minutes; Cipi's own checks need none of them"
        _ss_tools_install "$engines" "$kind"
    fi
    success "The Security Scanner is on for '${app}' ($(_ss_kind_label "$kind")): profile $(_ss_state "$app" | jq -r '.profile'), $(_ss_when "$app")$([[ "$(_ss_state "$app" | jq -r '.errors // "on"')" == off ]] || echo "; its logs are read for errors every 5 minutes")"
    [[ "$was" == true ]] || echo -e "  ${DIM}A first scan now: cipi secscan ${app} scan${NC}"
    return 0
}

_ss_off() {
    local app="$1"; shift
    unset ARG_purge 2>/dev/null || true; parse_args "$@"
    if ! secscan_enabled "$app" && [[ "${ARG_purge:-}" != true ]]; then info "The Security Scanner is already off for '${app}'"; return 0; fi
    _ss_save "$app" '.enabled = false' || { error "Could not save"; exit 1; }
    _ss_cron_sync
    if [[ "${ARG_purge:-}" == true ]]; then
        secscan_remove_app "$app"
        log_action "SECSCAN: ${app} off, reports and issues deleted"
        success "The Security Scanner is off for '${app}', and its reports and issues are deleted"
    else
        log_action "SECSCAN: ${app} off"
        success "The Security Scanner is off for '${app}': no more scans. Its reports and issues stay (off --purge deletes them)"
    fi
}

_ss_set() {
    local app="$1"; shift
    _ss_need_on "$app"
    (( $# >= 1 )) || { error "cipi secscan ${app} set profile=deep schedule=daily at=03:30 day=mon notify=always min_severity=high errors=off"; exit 1; }
    unset ARG_profile ARG_schedule ARG_at ARG_day ARG_notify ARG_min_severity ARG_errors 2>/dev/null || true
    local kv k v
    for kv in "$@"; do
        [[ "$kv" == *=* ]] || { error "'${kv}' — key=value"; exit 1; }
        k="${kv%%=*}"; v="${kv#*=}"; k="${k//-/_}"
        case "$k" in
            profile) ARG_profile="$v" ;; schedule) ARG_schedule="$v" ;; at) ARG_at="$v" ;; day) ARG_day="$v" ;; notify) ARG_notify="$v" ;; min_severity) ARG_min_severity="$v" ;; errors) ARG_errors="$v" ;;
            *) error "'${k}' is not a setting — profile, schedule, at, day, notify, min_severity, errors"; exit 1 ;;
        esac
    done
    _ss_apply_settings "$app" || exit 1
    _ss_cron_sync
    log_action "SECSCAN: ${app} settings ($*)"
    success "'${app}': profile $(_ss_state "$app" | jq -r '.profile'), $(_ss_when "$app"), notifications: $(_ss_state "$app" | jq -r '"\(.notify) (from \(.min_severity))"'), errors from its logs: $(_ss_state "$app" | jq -r '.errors // "on"')"
}

# ── A scan ───────────────────────────────────────────────────
_ss_posture() {   # <app> → {"waf": …, "rate_limits": …, "malware_scan": …, "backups": …}
    local app="$1" waf=null rate=null sj
    if [[ -f "${CIPI_LIB}/shield.sh" ]]; then
        declare -f shield_status_json >/dev/null 2>&1 || source "${CIPI_LIB}/shield.sh" 2>/dev/null || true
        if declare -f shield_status_json >/dev/null 2>&1 && sj=$(shield_status_json "$app" 2>/dev/null) && [[ -n "$sj" ]]; then
            waf=$(jq -c '.waf.mode // "off"' <<< "$sj" 2>/dev/null || echo null)
            rate=$(jq -c '(.rate // []) | length' <<< "$sj" 2>/dev/null || echo null)
        fi
    fi
    jq -n --argjson w "${waf:-null}" --argjson r "${rate:-null}" \
        --argjson m "$([[ -f "${SCAN_CRON:-/etc/cron.d/cipi-scan}" ]] && echo true || echo false)" \
        --argjson b "$([[ -f "${CIPI_CONFIG}/backup.json" ]] && echo true || echo false)" \
        '{waf: $w, rate_limits: $r, malware_scan: $m, backups: $b}'
}

_ss_context() {   # <app> <profile> <trigger> <work dir> → the scan's context, as JSON
    local app="$1" profile="$2" trigger="$3" work="$4"
    local kind domain php docroot home rel web envf ssl=false cert="" origin=false wpcore="" wpcontent="" tls
    kind=$(app_kind "$app"); domain=$(app_get "$app" domain); php=$(app_get "$app" php 2>/dev/null || true); docroot=$(app_get "$app" docroot 2>/dev/null || true)
    home="${SECSCAN_HOME_ROOT}/${app}"; rel="${home}/current"
    [[ -e "$rel" ]] || { [[ -d "${home}/htdocs" ]] && rel="${home}/htdocs"; }
    if [[ -n "$docroot" ]]; then web="${rel}/${docroot}"; elif [[ "$kind" == laravel ]]; then web="${rel}/public"; else web="$rel"; fi
    envf="${home}/shared/.env"; [[ -f "$envf" ]] || { [[ -f "${rel}/.env" && ! -L "${rel}/.env" ]] && envf="${rel}/.env"; }
    if tls=$(app_tls_files "$app" 2>/dev/null) && [[ -n "$tls" ]]; then ssl=true; cert="${tls%%$'\t'*}"; fi
    [[ "$(app_get "$app" ssl_origin_ca 2>/dev/null || true)" == true ]] && origin=true
    if [[ "$kind" == wordpress ]]; then
        declare -f fw_wp_core_dir >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
        wpcore="${rel}/$(fw_wp_core_dir "$docroot")"; wpcore="${wpcore%/}"; wpcontent="${rel}/$(fw_wp_content_dir "$docroot")"
    fi
    local as_app as_scan as_net
    if [[ "$SECSCAN_RUNAS" == direct ]]; then as_app='[]'; as_scan='[]'; as_net='[]'
    else
        as_app=$(jq -cn --arg u "$app" '["runuser", "-u", $u, "--"]')
        as_scan=$(jq -cn --arg u "$SECSCAN_USER" '["runuser", "-u", $u, "--"]')
        as_net=$(jq -cn --arg w "$SECSCAN_NET" --arg h "${work}/hosts" --arg u "$SECSCAN_USER" '[$w, $h, $u, "--"]')
    fi
    jq -n --arg app "$app" --arg kind "$kind" --arg domain "$domain" --arg php "$php" --arg home "$home" --arg rel "$rel" --arg web "$web" --arg env "$envf" \
        --arg pool "/etc/php/${php}/fpm/pool.d/${app}.conf" --arg profile "$profile" --arg trigger "$trigger" --arg dir "$(_ss_dir "$app")" --arg work "$work" \
        --arg connect "$SECSCAN_CONNECT" --argjson hp "$SECSCAN_HTTP_PORT" --argjson sp "$SECSCAN_HTTPS_PORT" --argjson ssl "$ssl" --arg cert "$cert" --argjson origin "$origin" \
        --arg wpcore "$wpcore" --arg wpcontent "$wpcontent" --arg ca "${SECSCAN_CA_FILE:-}" --argjson posture "$(_ss_posture "$app")" --argjson engines "$(_ss_engine_paths)" \
        --argjson as_app "$as_app" --argjson as_scan "$as_scan" --argjson as_net "$as_net" --arg shome "$(_ss_home)" --argjson timeouts "${SECSCAN_TIMEOUTS:-null}" \
        '{app: $app, kind: $kind, domain: $domain, php: $php, home: $home, release: $rel, webroot: $web, env_file: $env, php_fpm_pool: $pool, profile: $profile, trigger: $trigger,
          dir: $dir, work: $work, connect: $connect, http_port: $hp, https_port: $sp, ssl: $ssl, cert_file: $cert, origin_ca: $origin, ca_file: $ca, wp_core: $wpcore, wp_content: $wpcontent,
          posture: $posture, engines: $engines, as_app: $as_app, as_scan: $as_scan, as_net: $as_net, home_app: ($work + "/src"), home_scan: $shome, home_net: $shome, timeouts: $timeouts}'
}

_ss_workdir() {   # <app> → an empty work folder: lock/ and out/ for the scanner's user, src/ for the app's
    local app="$1" w="${SECSCAN_DIR}/.work/${1}" domain aliases
    [[ -n "$app" && "$w" == "${SECSCAN_DIR}/.work/"* ]] || return 1
    rm -rf "${w:?}" && mkdir -p "$w/lock" "$w/out" "$w/src" && chmod 711 "$w" && chmod 700 "$w/lock" "$w/out" "$w/src" || return 1
    if [[ "$SECSCAN_RUNAS" != direct ]]; then chown "$SECSCAN_USER" "$w/lock" "$w/out" && chown "$app" "$w/src" || return 1; fi
    domain=$(app_get "$app" domain)
    aliases=$(vault_read apps.json | jq -r --arg a "$app" '(.[$a].aliases // []) | map(select(test("^[A-Za-z0-9.-]+$"))) | join(" ")' 2>/dev/null || true)
    # The hosts file of the engines' namespace: the server's own, and the app's domains on this server.
    { grep -vE "[[:space:]]${domain//./\\.}([[:space:]]|\$)" /etc/hosts 2>/dev/null || true; echo "127.0.0.1 ${domain} ${aliases}"; } > "$w/hosts"
    chmod 644 "$w/hosts"
    echo "$w"
}

_ss_sev_rank() { case "$1" in critical) echo 0 ;; high) echo 1 ;; medium) echo 2 ;; low) echo 3 ;; *) echo 4 ;; esac; }

_ss_notify() {   # <app> <summary json> <asked for by hand: true|false>
    local app="$1" sum="$2" asked="$3" st mode min fresh n host
    st=$(_ss_state "$app"); mode=$(jq -r '.notify // "issues"' <<< "$st"); min=$(jq -r '.min_severity // "low"' <<< "$st")
    [[ "$mode" == off && "$asked" != true ]] && return 0
    declare -f cipi_notify >/dev/null 2>&1 || return 0
    fresh=$(jq -c --argjson m "$(_ss_sev_rank "$min")" '[.fresh[] | select(({"critical": 0, "high": 1, "medium": 2, "low": 3}[.severity] // 4) <= $m)]' <<< "$sum")
    n=$(jq 'length' <<< "$fresh"); host=$(hostname 2>/dev/null || echo server)
    local grade score open; grade=$(jq -r '.grade' <<< "$sum"); score=$(jq -r '.score' <<< "$sum")
    open=$(jq -r '.summary | "\(.critical) critical, \(.high) high, \(.medium) medium, \(.low) low"' <<< "$sum")
    if (( n > 0 )); then
        local worst; worst=$(jq -r '.[0].severity' <<< "$fresh")
        cipi_notify "Security scan of ${app}: ${n} new issue(s), the worst ${worst} — grade ${grade}" \
            "The Security Scanner found ${n} new or reopened issue(s) on ${app} (${host}).\n\n$(jq -r '.[] | "  \(.severity | ascii_upcase)  \(.code)  \(.title)"' <<< "$fresh")\n\nOpen now: ${open}. Grade ${grade} (${score}/100).\nThe report: cipi secscan ${app} report" secscan_issue
    elif [[ "$mode" == always || "$asked" == true ]]; then
        cipi_notify "Security scan of ${app}: grade ${grade}, nothing new" \
            "The Security Scanner ran on ${app} (${host}) and found nothing new$( [[ "$(jq '.fixed | length' <<< "$sum")" != 0 ]] && echo ", and $(jq '.fixed | length' <<< "$sum") issue(s) fixed" || true).\n\nOpen now: ${open}. Grade ${grade} (${score}/100).\nThe report: cipi secscan ${app} report" secscan_report
    fi
    return 0
}

_ss_scan() {
    local app="$1"; shift
    unset ARG_profile ARG_notify ARG_yes ARG_scheduled 2>/dev/null || true; parse_args "$@"
    _ss_need_on "$app"
    local scheduled="${ARG_scheduled:-false}" profile trigger=manual
    profile="${ARG_profile:-$(_ss_state "$app" | jq -r '.profile // "standard"')}"
    [[ "$scheduled" == true ]] && { trigger=schedule; profile=$(_ss_state "$app" | jq -r '.profile // "standard"'); }
    case "$profile" in quick|standard|deep|pentest) ;; *) error "--profile is quick, standard, deep or pentest"; exit 1 ;; esac
    if [[ "$profile" == pentest && "${ARG_yes:-}" != true ]]; then
        [[ -t 0 ]] || { error "The pentest profile runs OWASP ZAP's active scan: it follows the app's links and submits its forms, on the live app. --yes to go ahead"; exit 1; }
        echo -e "  ${YELLOW}The pentest profile runs OWASP ZAP's active scan: it follows the app's links and submits its forms, on the live app.${NC}"
        confirm "Run it on '${app}' now?" || { info "Not run"; return 0; }
    fi
    _ss_user_ensure || exit 1
    local d; d=$(_ss_dir "$app"); mkdir -p "$d/reports" && chmod 700 "$d" || { error "Could not make ${d}"; exit 1; }
    command -v flock >/dev/null 2>&1 && { exec 8>"${d}/.lock"; flock -n 8 || { error "A scan of '${app}' is already running"; exit 1; }; }
    local work sum rc=0 why="${TMPDIR:-/tmp}/.cipi-ss.$$"
    work=$(_ss_workdir "$app") || { error "Could not prepare the scan's work folder"; exit 1; }
    _ss_context "$app" "$profile" "$trigger" "$work" > "${work}/context.json" || { error "Could not describe the app to the scanner"; exit 1; }
    chmod 600 "${work}/context.json"
    _ss_is_json "$@" || [[ "$scheduled" == true ]] || step "Scanning '${app}' (${profile})..."
    sum=$(_ss_py scan "${work}/context.json" 2> "$why") || rc=$?
    rm -rf "${work:?}"
    if (( rc != 0 )) || [[ -z "$sum" ]]; then error "The scan of '${app}' did not finish: $(head -c 400 "$why" 2>/dev/null || true)"; rm -f "$why"; exit 1; fi
    rm -f "$why"
    log_action "SECSCAN: ${app} scanned (${profile}, ${trigger}) — grade $(jq -r '.grade' <<< "$sum"), $(jq -r '.summary.new' <<< "$sum") new, $(jq -r '.summary.open' <<< "$sum") open"
    if [[ "$scheduled" == true ]]; then _ss_notify "$app" "$sum" false || true
    elif [[ "${ARG_notify:-}" == true ]]; then _ss_notify "$app" "$sum" true || true; fi
    if _ss_is_json "$@"; then jq . <<< "$sum"; return 0; fi
    [[ "$scheduled" == true ]] && return 0
    _ss_py report "$d" "$(jq -r '.id' <<< "$sum")" text
}

# ── The app's own errors ─────────────────────────────────────
_ss_error_logs() {   # <app> → [{"path": …, "format": laravel|symfony|php|nginx|generic}]
    local app="$1" kind home out='[]' f lr="${SECSCAN_LOG_ROOT}/${1}" docroot wplog
    kind=$(app_kind "$app"); home="${SECSCAN_HOME_ROOT}/${app}"
    _ss_log_add() { [[ -f "$1" && ! -L "$1" ]] && out=$(jq -c --arg p "$1" --arg f "$2" 'if any(.[]; .path == $p) then . else . + [{path: $p, format: $f}] end' <<< "$out"); return 0; }
    _ss_log_add "${lr}/nginx-error.log" nginx
    case "$kind" in
        laravel)
            while IFS= read -r f; do _ss_log_add "$f" laravel; done < <(find "${home}/shared/storage/logs" -maxdepth 1 -type f -name 'laravel*.log' -mtime -2 2>/dev/null | sort) ;;
        symfony) _ss_log_add "${home}/shared/var/log/prod.log" symfony ;;
        wordpress)
            declare -f fw_wp_content_dir >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
            docroot=$(app_get "$app" docroot 2>/dev/null || true)
            _ss_log_add "${home}/shared/$(fw_wp_content_dir "$docroot")/debug.log" php
            _ss_log_add "${home}/current/$(fw_wp_content_dir "$docroot")/debug.log" php
            _ss_log_add "${home}/logs/wordpress.log" php
            wplog=$(grep -m1 -E '^WP_DEBUG_LOG=/' "${home}/shared/.env" 2>/dev/null | cut -d= -f2- | tr -d "\"'" || true)
            [[ "$wplog" == "${home}/"* && "$wplog" != *..* ]] && _ss_log_add "$wplog" php ;;
        node|laravel-rust|laravel-go)
            for f in "${lr}"/*.log; do case "$(basename "$f")" in nginx-*|deploy.log) continue ;; esac; _ss_log_add "$f" generic; done ;;
    esac
    printf '%s\n' "$out"
}

_ss_notify_errors() {   # <app> <the collection's summary>
    local app="$1" sum="$2" n host first
    n=$(jq '.fresh | length' <<< "$sum"); (( n > 0 )) || return 0
    [[ "$(_ss_state "$app" | jq -r '.notify // "issues"')" == off ]] && return 0
    declare -f cipi_notify >/dev/null 2>&1 || return 0
    host=$(hostname 2>/dev/null || echo server); first=$(jq -r '.fresh[0].title' <<< "$sum")
    local total; total=$(( $(jq '.new | length' <<< "$sum") + $(jq '.reopened | length' <<< "$sum") ))
    cipi_notify "Error in ${app}: ${first:0:110}$( (( total > 1 )) && echo " — and $(( total - 1 )) more" || true)" \
        "The logs of ${app} (${host}) show $( (( total > 1 )) && echo "${total} errors that are" || echo "an error that is") new, or back after a while.\n\n$(jq -r '.fresh[] | "  \(.code)  \(.title[0:160])\n         \(.where)"' <<< "$sum")\n\nEach is one issue, however many times it happens: cipi secscan ${app} errors" secscan_error
    return 0
}

# What the logs say since last time, for every app that has the scanner on with errors=on (or one app).
secscan_collect_errors() {
    local only="${1:-}" a d ctx sum
    command -v flock >/dev/null 2>&1 || flock() { shift 3; "$@"; }
    while IFS= read -r a; do
        _ss_app_ok "$a" || continue
        [[ -z "$only" || "$only" == "$a" ]] || continue
        d=$(_ss_dir "$a"); mkdir -p "$d" && chmod 700 "$d" || continue
        ctx="${d}/.errors-context.json"
        jq -n --arg a "$a" --arg d "$d" --argjson l "$(_ss_error_logs "$a")" '{app: $a, dir: $d, logs: $l, quiet_days: 7}' > "$ctx" || continue
        sum=$(flock -n -E 0 "${d}/.errors.lock" python3 -I "$SECSCAN_PY" errors "$ctx" 2>/dev/null) || sum=""
        rm -f "$ctx"
        [[ -n "$sum" ]] || continue
        [[ -n "$only" ]] && printf '%s\n' "$sum"
        _ss_notify_errors "$a" "$sum" || true
    done < <(vault_read apps.json 2>/dev/null | jq -r 'to_entries[] | select((.value.secscan.enabled // false) == true and (.value.secscan.errors // "on") != "off") | .key' 2>/dev/null || true)
    return 0
}

# ── Reading ──────────────────────────────────────────────────
secscan_status_json() {   # <app>
    local app="$1" st s='{"last":null,"counts":{"critical":0,"high":0,"medium":0,"low":0},"open":0,"errors_open":0,"by_status":{"open":0,"ack":0,"fixed":0,"false_positive":0}}'
    st=$(_ss_state "$app")
    [[ -f "$(_ss_dir "$app")/issues.json" ]] && s=$(_ss_py status "$(_ss_dir "$app")" 2>/dev/null || echo "$s")
    jq -n --arg a "$app" --arg k "$(app_kind "$app")" --arg d "$(app_get "$app" domain)" --argjson st "$st" --argjson s "$s" --arg w "$(_ss_when "$app")" --arg c "$(_ss_cron_line "$app")" \
        '{app: $a, kind: $k, domain: $d, enabled: ($st.enabled // false), since: ($st.since // null), profile: ($st.profile // "standard"), schedule: ($st.schedule // "weekly"),
          at: ($st.at // null), day: ($st.day // null), notify: ($st.notify // "issues"), min_severity: ($st.min_severity // "low"), errors: ($st.errors // "on"),
          next: (if ($st.enabled // false) then $w else null end), cron: (if $c == "" then null else $c end)} + $s'
}

_ss_status() {
    local app="$1"; shift
    local j; j=$(secscan_status_json "$app")
    if _ss_is_json "$@"; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}Security Scanner — ${app}${NC}"
    if [[ "$(jq -r '.enabled' <<< "$j")" != true ]]; then echo -e "  Off: cipi secscan ${app} on\n"; [[ "$(jq -r '.last' <<< "$j")" == null ]] && return 0; fi
    printf "  %-10s %s\n" "Scans" "$(jq -r 'if .enabled then "profile \(.profile), \(.next)" else "none (off)" end' <<< "$j")" \
        "Notify" "$(jq -r '"\(.notify), from \(.min_severity)"' <<< "$j")" \
        "Last scan" "$(jq -r 'if .last then "\(.last.at) — grade \(.last.grade) (\(.last.score)/100), \(.last.profile)" else "never: cipi secscan \(.app) scan" end' <<< "$j")" \
        "Open" "$(jq -r '.counts | "\(.critical) critical, \(.high) high, \(.medium) medium, \(.low) low"' <<< "$j")" \
        "Errors" "$(jq -r 'if .errors == "off" then "its logs are not read (errors=off)" else "\(.errors_open) open, from its logs" end' <<< "$j")" \
        "Register" "$(jq -r '.by_status | "\(.open) open, \(.ack) known, \(.fixed) fixed, \(.false_positive) false positive"' <<< "$j")"
    echo -e "\n  ${DIM}cipi secscan ${app} issues · cipi secscan ${app} report${NC}\n"
}

_ss_issues() {
    local app="$1"; shift
    unset ARG_status ARG_severity ARG_category 2>/dev/null || true; parse_args "$@"
    local st="${ARG_status:-active}"; st="${st//-/_}"
    [[ -z "${ARG_category:-}" || "$ARG_category" =~ ^[a-z-]{2,20}$ ]] || { error "--category is a word: errors, exposure, dependencies…"; exit 1; }
    case "$st" in active|open|ack|fixed|false_positive|all) ;; *) error "--status is active, open, ack, fixed, false_positive or all"; exit 1 ;; esac
    [[ -z "${ARG_severity:-}" || "$ARG_severity" =~ ^(critical|high|medium|low)$ ]] || { error "--severity is critical, high, medium or low"; exit 1; }
    local j; j=$(_ss_py issues "$(_ss_dir "$app")" "$(jq -cn --arg s "$st" --arg v "${ARG_severity:-}" --arg c "${ARG_category:-}" '{status: $s, severity: $v, category: $c}')") || { error "The issues of '${app}' could not be read"; exit 1; }
    if _ss_is_json "$@"; then jq --arg a "$app" '{app: $a} + .' <<< "$j"; return 0; fi
    echo ""
    if [[ "$(jq '.issues | length' <<< "$j")" == 0 ]]; then
        [[ "$(jq -r '.last' <<< "$j")" == null ]] && echo -e "  No scan yet: cipi secscan ${app} scan\n" || echo -e "  No issue $( [[ "$st" == active ]] && echo "open" || echo "in that state").\n"
        return 0
    fi
    printf "  %-10s %-9s %-15s %-5s %s\n" "CODE" "SEVERITY" "STATE" "$([[ "${ARG_category:-}" == errors ]] && echo TIMES || echo SEEN)" "ISSUE"
    jq -r '.issues[] | [.code, .severity, .status, ((if .category == "errors" then (.count // .seen) else .seen end) | tostring), .title] | @tsv' <<< "$j" | while IFS=$'\t' read -r c s t n title; do
        printf "  %-10s %-9s %-15s %-5s %s\n" "$c" "$s" "${t//_/ }" "$n" "${title:0:110}"
    done
    echo -e "\n  ${DIM}One of them: cipi secscan ${app} issue <code> — then ack, fixed, false-positive --note='…', reopen${NC}\n"
}

_ss_issue() {
    local app="$1"; shift
    local code="${1:-}"; shift || true
    [[ "$code" =~ ^[A-Za-z0-9]{1,8}-[0-9]{1,6}$ ]] || { error "cipi secscan ${app} issue <code> [ack|fixed|false-positive|reopen] [--note='…'] — the codes: cipi secscan ${app} issues"; exit 1; }
    local act="show"; [[ -n "${1:-}" && "${1:-}" != --* ]] && { act="$1"; shift; }
    unset ARG_note 2>/dev/null || true; parse_args "$@"
    case "$act" in show|ack|fixed|false-positive|false_positive|reopen) ;; *) error "An issue is: ack, fixed, false-positive, reopen"; exit 1 ;; esac
    local why="${TMPDIR:-/tmp}/.cipi-ss.$$" j who
    who=$(_get_session_key_name 2>/dev/null || true)
    if ! j=$(_ss_py issue "$(_ss_dir "$app")" "$code" "$act" "${ARG_note:-}" "$who" 2> "$why"); then error "$(cat "$why" 2>/dev/null || echo "Could not change ${code}")"; rm -f "$why"; exit 1; fi
    rm -f "$why"
    [[ "$act" == show ]] || log_action "SECSCAN: ${app} ${code} → ${act}${ARG_note:+ (${ARG_note})}"
    if _ss_is_json "$@"; then jq . <<< "$j"; return 0; fi
    if [[ "$act" != show ]]; then success "${code}: $(jq -r '.status | gsub("_"; " ")' <<< "$j")"; return 0; fi
    echo -e "\n${BOLD}$(jq -r '.code' <<< "$j")${NC} — $(jq -r '.title' <<< "$j")"
    printf "  %-10s %s\n" "Severity" "$(jq -r '.severity' <<< "$j")" "State" "$(jq -r '.status | gsub("_"; " ")' <<< "$j")" \
        "Found" "$(jq -r '"first \(.first_seen), last \(.last_seen) — in \(.seen) scan(s), reopened \(.reopened // 0) time(s)"' <<< "$j")" \
        "By" "$(jq -r '"\(.source)\(if (.ref // "") != "" then " · " + .ref else "" end)"' <<< "$j")" \
        "Evidence" "$(jq -r '.evidence // ""' <<< "$j")" "Fix" "$(jq -r '.remedy // ""' <<< "$j")"
    [[ -n "$(jq -r '.note // ""' <<< "$j")" ]] && printf "  %-10s %s\n" "Note" "$(jq -r '.note' <<< "$j")"
    echo ""
}

_ss_report() {
    local app="$1"; shift
    local id="latest"; [[ -n "${1:-}" && "${1:-}" != --* ]] && { id="$1"; shift; }
    unset ARG_format 2>/dev/null || true; parse_args "$@"
    local fmt="${ARG_format:-text}"; _ss_is_json "$@" && fmt=json
    case "$fmt" in text|json|md|html) ;; *) error "--format is text, json, md or html"; exit 1 ;; esac
    [[ "$id" == latest || "$id" =~ ^[0-9]{8}-[0-9]{6}x*$ ]] || { error "A report's id looks like 20261218-031700 — cipi secscan ${app} reports"; exit 1; }
    _ss_py report "$(_ss_dir "$app")" "$id" "$fmt" 2>/dev/null || { error "$([[ "$id" == latest ]] && echo "No report yet: cipi secscan ${app} scan" || echo "No report ${id} — cipi secscan ${app} reports")"; exit 1; }
}

_ss_reports() {
    local app="$1"; shift
    local j; j=$(_ss_py reports "$(_ss_dir "$app")")
    if _ss_is_json "$@"; then jq --arg a "$app" '{app: $a, reports: .}' <<< "$j"; return 0; fi
    echo ""
    [[ "$(jq 'length' <<< "$j")" == 0 ]] && { echo -e "  No report yet: cipi secscan ${app} scan\n"; return 0; }
    printf "  %-17s %-21s %-9s %-6s %s\n" "REPORT" "WHEN" "PROFILE" "GRADE" "OPEN (C/H/M/L) · NEW"
    jq -r '.[] | [.id, .finished_at, .profile, "\(.grade) \(.score)", "\(.summary.critical)/\(.summary.high)/\(.summary.medium)/\(.summary.low) · \(.summary.new)"] | @tsv' <<< "$j" \
        | while IFS=$'\t' read -r id at p g o; do printf "  %-17s %-21s %-9s %-6s %s\n" "$id" "$at" "$p" "$g" "$o"; done
    echo ""
}

secscan_remove_app() {   # <app> — its reports and issues go with it
    _ss_app_ok "${1:-}" || return 0
    rm -rf "${SECSCAN_DIR:?}/${1}" "${SECSCAN_DIR:?}/.work/${1}" 2>/dev/null || true
    _ss_cron_sync 2>/dev/null || true
    return 0
}

_ss_list() {
    local rows='[]' a
    while IFS= read -r a; do
        _ss_app_ok "$a" || continue
        rows=$(jq -c --argjson s "$(secscan_status_json "$a")" '. + [$s]' <<< "$rows")
    done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]?' 2>/dev/null || true)
    if _ss_is_json "$@"; then jq -n --argjson a "$rows" --argjson t "$(secscan_tools_json)" '{apps: $a, tools: $t}'; return 0; fi
    echo ""
    printf "  %-16s %-10s %-6s %-9s %-26s %-7s %-15s %s\n" "APP" "TYPE" "STATE" "PROFILE" "SCANS" "GRADE" "OPEN (C/H/M/L)" "ERRORS"
    jq -r '.[] | [.app, .kind, (if .enabled then "on" else "off" end), .profile, (.next // "-"), (if .last then "\(.last.grade) \(.last.score)" else "-" end), "\(.counts.critical)/\(.counts.high)/\(.counts.medium)/\(.counts.low)", (if .enabled and .errors != "off" then (.errors_open | tostring) else "-" end)] | @tsv' <<< "$rows" \
        | while IFS=$'\t' read -r a k e p n g o er; do printf "  %-16s %-10s %-6s %-9s %-26s %-7s %-15s %s\n" "$a" "$(_ss_kind_label "$k")" "$e" "$p" "$n" "$g" "$o" "$er"; done
    echo ""
}

secscan_command() {
    local first="${1:-list}"
    case "$first" in
        list|--json) [[ "$first" == list ]] && shift || true; _ss_list "$@"; return 0 ;;
        tools) shift; _ss_tools "$@"; return 0 ;;
        collect-errors) shift; secscan_collect_errors "${1:-}" >/dev/null; return 0 ;;
        wpscan-token) shift; _ss_wpscan_token "$@"; return 0 ;;
    esac
    local app="$first"; shift
    _ss_need_app "$app"
    local sub="${1:-status}"; [[ $# -gt 0 ]] && shift
    case "$sub" in
        on)        _ss_on "$app" "$@" ;;
        off)       _ss_off "$app" "$@" ;;
        set)       _ss_set "$app" "$@" ;;
        scan|run)  _ss_scan "$app" "$@" ;;
        status)    _ss_status "$app" "$@" ;;
        --json)    _ss_status "$app" --json ;;
        issues)    _ss_issues "$app" "$@" ;;
        issue)     _ss_issue "$app" "$@" ;;
        report)    _ss_report "$app" "$@" ;;
        reports)   _ss_reports "$app" "$@" ;;
        errors)    _ss_issues "$app" --category=errors "$@" ;;
        *) error "Use: cipi secscan <app> on|off|set|scan|status|issues|issue|report|reports|errors"; exit 1 ;;
    esac
}
