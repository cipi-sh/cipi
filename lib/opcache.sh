#!/bin/bash
#############################################
# Cipi — OPcache, sized to the server (cipi php opcache)
#
# One PHP-FPM per PHP version serves every app on that version, and its
# OPcache is one block of shared memory for all of them. Its size is the
# master's, not a pool's (PHP_INI_SYSTEM). PHP's own — 128 MB, 8 MB of
# strings, 10 000 files — is the same on a 1 GB VPS and on a 64 GB server, and
# a cache that is full says nothing: PHP restarts it, or stops caching what
# does not fit and compiles those files at every request, for every app.
#
# Releases make it fill sooner than elsewhere: each deploy is a new folder,
# so its files enter the cache under new names while those of the releases
# before stay until PHP notices they are gone.
#
#   /etc/php/<ver>/fpm/conf.d/90-cipi-opcache.ini
#
# is Cipi's: sizes for the RAM of the server, written when PHP is installed
# (setup, cipi php install), by the migration, and again by `cipi php opcache
# tune` after the server was resized.
#
#   RAM (as the kernel counts it)   memory   strings   files
#   under 2 GB                      128 MB   16 MB     32 531
#   2 GB                            192 MB   24 MB     32 531
#   4 GB                            256 MB   32 MB     65 407
#   8 GB                            384 MB   48 MB     65 407
#   16 GB and more                  512 MB   64 MB     130 987
#
#   a default      The file is read before 99-cipi.ini, which is where `cipi
#                  ini set` writes: opcache.memory_consumption set there is a
#                  choice, and stays. This file is what there is under it.
#   a ceiling      The memory is taken from the RAM as scripts are cached,
#                  not when PHP-FPM starts: a size the code does not fill costs
#                  nothing. Each PHP version has a cache, and a size, of its own.
#   by RAM         …because RAM is what a server can give. What a cache needs
#                  is the code it holds — apps, files, releases — and only the
#                  cache knows that: `cipi php opcache` shows how full it is,
#                  and the monitor says when it is full (cipi monitor).
#   the files      PHP rounds the number up to the next of its primes; these
#                  are those primes.
#
# One line of the file is not a size: opcache.validate_permission = 1. PHP
# gives a script that is in the cache without opening its file — so, the
# cache being one for every pool, it gave it to a pool whose user cannot read
# that file, past open_basedir and the permissions of the other app's home:
# its wp-config.php, its bootstrap/cache/config.php. With the line, PHP asks
# first whether the pool's user may read the file. Octane apps have a PHP,
# and a cache, of their own each: nothing to share.
#############################################

[[ -z "${OPCACHE_MEMINFO:-}" ]] && OPCACHE_MEMINFO="/proc/meminfo"
[[ -z "${OPCACHE_PHP_ETC:-}" ]] && OPCACHE_PHP_ETC="/etc/php"
[[ -z "${OPCACHE_RUN_DIR:-}" ]] && OPCACHE_RUN_DIR="/run/php"
[[ -z "${OPCACHE_PROBE:-}" ]]   && OPCACHE_PROBE="/usr/local/share/cipi/opcache-probe.php"
# The three sizes, in the order every function here gives them.
OPCACHE_SIZE_KEYS="opcache.memory_consumption opcache.interned_strings_buffer opcache.max_accelerated_files"
# What PHP takes when nothing says otherwise.
OPCACHE_PHP_DEFAULTS="128 8 10000"

_opcache_ver_ok() { [[ "${1:-}" =~ ^[0-9]{1,2}\.[0-9]{1,2}$ ]]; }

opcache_ram_mb() {
    local r
    r=$(awk '/^MemTotal:/ { printf "%d", $2 / 1024; exit }' "$OPCACHE_MEMINFO" 2>/dev/null || true)
    [[ "$r" =~ ^[0-9]+$ ]] || r=0
    echo "$r"
}

# "<memory MB> <strings MB> <files>" for a server with <RAM MB>. A "2 GB"
# server reports a little less than 2048 MB: the steps leave room for that.
opcache_sizes_for() {   # <ram MB>
    local ram="${1:-0}"
    [[ "$ram" =~ ^[0-9]+$ ]] || ram=0
    if   (( ram >= 15000 )); then echo "512 64 130987"
    elif (( ram >= 7400 ));  then echo "384 48 65407"
    elif (( ram >= 3600 ));  then echo "256 32 65407"
    elif (( ram >= 1800 ));  then echo "192 24 32531"
    else                          echo "128 16 32531"
    fi
}

opcache_file() { echo "${OPCACHE_PHP_ETC}/${1}/fpm/conf.d/90-cipi-opcache.ini"; }

# The PHP versions with a PHP-FPM configuration, one per line.
opcache_versions() {
    local d v
    for d in "${OPCACHE_PHP_ETC}"/*/fpm/conf.d; do
        [[ -d "$d" && ! -L "$d" ]] || continue
        v="${d#"${OPCACHE_PHP_ETC}/"}"; v="${v%%/*}"
        _opcache_ver_ok "$v" && echo "$v"
    done | sort -V
}

opcache_file_text() {   # <ram MB>
    local ram="$1" mem str files
    read -r mem str files <<< "$(opcache_sizes_for "$ram")"
    cat <<EOF
; Written by Cipi: OPcache sized to this server (${ram} MB of RAM). Rewritten by
; \`cipi php opcache tune\` and by updates — a value of your own goes in
; 99-cipi.ini, read after this file:  cipi ini set opcache.memory_consumption=512
; How full the cache is:  cipi php opcache
opcache.memory_consumption = ${mem}
opcache.interned_strings_buffer = ${str}
opcache.max_accelerated_files = ${files}
; One PHP-FPM serves every app on this PHP version and they share this cache:
; a script in it is given only to a pool whose user may read the file.
opcache.validate_permission = 1
EOF
}

# Writes the file of PHP <ver> for this server's RAM. Prints "changed" when
# the file was not there or said something else: that PHP-FPM has to restart
# to take it (the sizes are read when the master starts).
opcache_defaults_write() {   # <ver>
    local v="${1:-}" f dir tmp ram
    _opcache_ver_ok "$v" || return 1
    f=$(opcache_file "$v"); dir="${f%/*}"
    [[ -d "$dir" && ! -L "$dir" ]] || return 1
    ram=$(opcache_ram_mb)
    # Not a .ini while it is written: PHP reads every *.ini of the folder.
    tmp=$(mktemp "${dir}/.cipi-opcache.XXXXXX") || return 1
    opcache_file_text "$ram" > "$tmp" && chmod 644 "$tmp" || { rm -f "$tmp"; return 1; }
    if [[ -f "$f" && ! -L "$f" ]] && cmp -s "$tmp" "$f"; then
        rm -f "$tmp"
        return 0
    fi
    [[ -L "$f" ]] && rm -f "$f"
    mv -f "$tmp" "$f" || { rm -f "$tmp"; return 1; }
    echo changed
}

# The value of <key> in an ini file: its last line for it, without blanks.
_opcache_ini_value() {   # <file> <key>
    [[ -f "${1:-}" ]] || return 0
    awk -F= -v k="$2" '{ n = $1; gsub(/[[:space:]]/, "", n) } n == k { v = $2; gsub(/[[:space:]]/, "", v); last = v } END { if (last != "") print last }' "$1" 2>/dev/null || true
}

# What Cipi's file gives <key> on PHP <ver> — nothing when it gives none.
opcache_default_read() {   # <ver> <key>
    _opcache_ver_ok "${1:-}" || return 0
    case " ${OPCACHE_SIZE_KEYS} " in *" ${2:-} "*) ;; *) return 0 ;; esac
    _opcache_ini_value "$(opcache_file "$1")" "$2"
}

# "<value> <set by>" of <key> for the PHP-FPM of <ver>: ini (cipi ini set),
# cipi (this file), php (PHP's own).
opcache_setting() {   # <ver> <key>
    local v="$1" key="$2" val i=0 k
    val=$(_opcache_ini_value "${OPCACHE_PHP_ETC}/${v}/fpm/conf.d/99-cipi.ini" "$key")
    [[ "$val" =~ ^[0-9]+$ ]] && { echo "${val} ini"; return 0; }
    val=$(opcache_default_read "$v" "$key")
    [[ "$val" =~ ^[0-9]+$ ]] && { echo "${val} cipi"; return 0; }
    for k in $OPCACHE_SIZE_KEYS; do
        i=$(( i + 1 ))
        [[ "$k" == "$key" ]] && { echo "$(cut -d' ' -f"$i" <<< "$OPCACHE_PHP_DEFAULTS") php"; return 0; }
    done
    echo "0 php"
}

# The state of the cache of PHP <ver>'s PHP-FPM, as JSON; nothing (and 1)
# when it does not answer. Asked through the placeholder pool of that PHP.
opcache_probe() {   # <ver>
    local v="${1:-}" sock out
    _opcache_ver_ok "$v" || return 1
    sock="${OPCACHE_RUN_DIR}/php${v}-fpm.sock"
    [[ -S "$sock" && -f "$OPCACHE_PROBE" ]] || return 1
    command -v php >/dev/null 2>&1 || return 1
    out=$(timeout 15 php -d display_errors=0 "$OPCACHE_PROBE" "$sock" 2>/dev/null) || return 1
    # Numbers and flags of a known shape, or nothing.
    jq -ce 'select(type == "object" and (.enabled | type) == "boolean" and (.memory.total | type) == "number"
                   and (.keys | type) == "number" and (.max_keys | type) == "number")' <<< "$out" 2>/dev/null
}

# The whole picture of PHP <ver>, as JSON: what it is sized to and by whom,
# what its cache holds now, and whether it needs a look.
#   state  ok       room left
#          tight    over 90% of the memory or of the keys
#          full     PHP says the cache is full: what does not fit is compiled
#                   at every request
#          unknown  PHP-FPM did not answer (or OPcache is off)
opcache_status_json() {   # <ver>
    local v="$1" key val by sized='{}' probe='null' short
    for key in $OPCACHE_SIZE_KEYS; do
        read -r val by <<< "$(opcache_setting "$v" "$key")"
        case "$key" in *memory_consumption) short=memory_mb ;; *interned_strings_buffer) short=strings_mb ;; *) short=files ;; esac
        sized=$(jq -c --arg k "$short" --argjson v "${val:-0}" --arg by "$by" '. + {($k): $v, ($k + "_by"): $by}' <<< "$sized")
    done
    probe=$(opcache_probe "$v") || probe='null'
    [[ -n "$probe" ]] || probe='null'
    jq -nc --arg v "$v" --argjson ram "$(opcache_ram_mb)" --argjson sized "$sized" --argjson s "$probe" \
        --argjson def "$(jq -nc --arg t "$(opcache_sizes_for "$(opcache_ram_mb)")" '$t | split(" ") | map(tonumber) | {memory_mb: .[0], strings_mb: .[1], files: .[2]}')" \
        --argjson has_file "$([[ -f "$(opcache_file "$v")" ]] && echo true || echo false)" '
        def pct(a; b): if b > 0 then ((a * 1000 / b) | floor) / 10 else 0 end;
        ($s != null and ($s.enabled // false)) as $on
        | (if $on then pct($s.memory.used + $s.memory.wasted; $s.memory.total) else null end) as $mem_pct
        | (if $on then pct($s.keys; $s.max_keys) else null end) as $keys_pct
        | (if ($on | not) then "unknown"
           elif ($s.full // false) and (($s.restart_pending // false) | not) then "full"
           elif $mem_pct >= 90 or $keys_pct >= 90 then "tight"
           else "ok" end) as $state
        | {php: $v, ram_mb: $ram, sized: $sized, for_this_ram: $def, file: $has_file,
           answers: ($s != null), enabled: $on, state: $state,
           memory_percent: $mem_pct, keys_percent: $keys_pct,
           validate_permission: (if $s != null then ($s.settings.validate_permission // false) else null end),
           cache: (if $on then {memory: $s.memory, strings: $s.strings, scripts: $s.scripts, keys: $s.keys,
                                max_keys: $s.max_keys, hits: $s.hits, misses: $s.misses,
                                hit_percent: pct($s.hits; $s.hits + $s.misses),
                                restarts: $s.restarts, started: $s.started, last_restart: $s.last_restart,
                                running_php: $s.php} else null end)}'
}

# What to run when the cache of <ver> is short of room: more memory when the
# memory is what is short, more files when the keys are — half as much again,
# and the next prime for the files.
opcache_advice() {   # <status json>
    jq -r '
        def more: (. * 1.5 / 64 | ceil) * 64;
        def primes: [32531, 65407, 130987, 262237, 524521, 1048793];
        . as $j
        | if ($j.state == "full" or $j.state == "tight") then
            ( if (($j.memory_percent // 0) >= 90 or ($j.cache.restarts.memory // 0) > 0)
                then "cipi ini set opcache.memory_consumption=\($j.sized.memory_mb | more) --php=\($j.php)" else empty end ),
            ( if (($j.keys_percent // 0) >= 90 or ($j.cache.restarts.keys // 0) > 0)
                then "cipi ini set opcache.max_accelerated_files=\([primes[] | select(. > $j.sized.files)][0] // 1048793) --php=\($j.php)" else empty end )
          else empty end' <<< "$1" 2>/dev/null || true
}

_opcache_mb() { awk -v b="${1:-0}" 'BEGIN { printf "%.1f MB", b / 1048576 }'; }

_opcache_by() {
    case "${1:-}" in
        ini)  echo "set with cipi ini" ;;
        cipi) echo "by Cipi, for the RAM" ;;
        *)    echo "PHP's own" ;;
    esac
}

_opcache_show() {   # <status json>
    local j="$1" v state
    v=$(jq -r '.php' <<< "$j"); state=$(jq -r '.state' <<< "$j")
    echo -e "\n${BOLD}OPcache — PHP ${v}${NC}  ${DIM}one cache for every app on PHP ${v}${NC}"
    echo -e "  Sized      $(jq -r '.sized.memory_mb' <<< "$j") MB ${DIM}($(_opcache_by "$(jq -r '.sized.memory_mb_by' <<< "$j")"))${NC}, strings $(jq -r '.sized.strings_mb' <<< "$j") MB ${DIM}($(_opcache_by "$(jq -r '.sized.strings_mb_by' <<< "$j")"))${NC}, $(jq -r '.sized.files' <<< "$j") files ${DIM}($(_opcache_by "$(jq -r '.sized.files_by' <<< "$j")"))${NC}"
    if [[ "$(jq -r '.answers' <<< "$j")" != true ]]; then
        echo -e "  ${YELLOW}PHP-FPM ${v} did not answer${NC} ${DIM}— what the cache holds is not known (systemctl status php${v}-fpm)${NC}"
        return 0
    fi
    if [[ "$(jq -r '.enabled' <<< "$j")" != true ]]; then
        echo -e "  ${YELLOW}OPcache is off${NC} ${DIM}on PHP ${v}: every request compiles its files${NC}"
        return 0
    fi
    local used total wasted
    used=$(jq -r '.cache.memory.used' <<< "$j"); total=$(jq -r '.cache.memory.total' <<< "$j"); wasted=$(jq -r '.cache.memory.wasted' <<< "$j")
    echo -e "  Memory     $(_opcache_mb "$used") of $(_opcache_mb "$total") used ${DIM}($(jq -r '.memory_percent' <<< "$j")% with $(_opcache_mb "$wasted") wasted)${NC}"
    echo -e "  Strings    $(_opcache_mb "$(jq -r '.cache.strings.used' <<< "$j")") of $(_opcache_mb "$(jq -r '.cache.strings.total' <<< "$j")")"
    echo -e "  Files      $(jq -r '.cache.scripts' <<< "$j") cached — $(jq -r '.cache.keys' <<< "$j") keys of $(jq -r '.cache.max_keys' <<< "$j") ${DIM}($(jq -r '.keys_percent' <<< "$j")%)${NC}"
    echo -e "  Found      $(jq -r '.cache.hit_percent' <<< "$j")% of the requests for a script ${DIM}— restarted for room: $(jq -r '.cache.restarts.memory' <<< "$j") (memory), $(jq -r '.cache.restarts.keys' <<< "$j") (files), since $(date -d "@$(jq -r '.cache.started' <<< "$j")" '+%Y-%m-%d %H:%M' 2>/dev/null || echo '?')${NC}"
    if [[ "$(jq -r '.validate_permission' <<< "$j")" != true ]]; then
        echo -e "  ${YELLOW}Shared without a check${NC} ${DIM}— a cached script is given to any pool of PHP ${v}, whoever may read its file: cipi php opcache tune${NC}"
    fi
    case "$state" in
        full)  echo -e "  ${RED}Full${NC} — what does not fit is compiled at every request, for every app on PHP ${v}" ;;
        tight) echo -e "  ${YELLOW}Nearly full${NC}" ;;
        *)     echo -e "  ${GREEN}Room left${NC}" ;;
    esac
    local line
    while IFS= read -r line; do
        [[ -n "$line" ]] && echo -e "  ${DIM}More room:${NC} ${CYAN}${line}${NC}"
    done < <(opcache_advice "$j")
    if [[ "$(jq -r '.file' <<< "$j")" != true ]]; then
        echo -e "  ${DIM}Not sized by Cipi yet: ${CYAN}cipi php opcache tune ${v}${NC}"
    fi
    return 0
}

# cipi php opcache [<ver>] [--json]
_opcache_status_cmd() {
    local want="" a json=false v list out='[]' j
    for a in "$@"; do
        case "$a" in
            --json) json=true ;;
            --*) error "Unknown option '${a}' — cipi php opcache [<ver>] [--json]"; exit 1 ;;
            *) want="$a" ;;
        esac
    done
    if [[ -n "$want" ]]; then
        _opcache_ver_ok "$want" && [[ -d "${OPCACHE_PHP_ETC}/${want}/fpm/conf.d" ]] \
            || { error "PHP ${want} is not installed (cipi php list)"; exit 1; }
        list="$want"
    else
        list=$(opcache_versions)
        [[ -n "$list" ]] || { error "No PHP-FPM found under ${OPCACHE_PHP_ETC}"; exit 1; }
    fi
    for v in $list; do
        j=$(opcache_status_json "$v") || continue
        [[ -n "$j" ]] || continue
        if [[ "$json" == true ]]; then out=$(jq -c --argjson j "$j" '. + [$j]' <<< "$out"); else _opcache_show "$j"; fi
    done
    if [[ "$json" == true ]]; then
        jq -n --argjson list "$out" --argjson ram "$(opcache_ram_mb)" '{ram_mb: $ram, php: $list}'
    else
        echo -e "\n  ${DIM}Sizes are for the server's RAM ($(opcache_ram_mb) MB); one of your own: cipi ini set opcache.memory_consumption=<MB> --php=<ver>${NC}"
        echo -e "  ${DIM}After the server was resized: cipi php opcache tune${NC}\n"
    fi
}

# PHP-FPM <ver> takes the file: tested first, restarted when it holds. Put
# back as it was (<before>: a file with the old text, or - for "no file")
# when PHP-FPM refuses the configuration. 0 restarted, 1 refused or not
# restarted.
opcache_restart_fpm() {   # <ver> [<file with the text before>|-]
    local v="$1" before="${2:--}" f
    f=$(opcache_file "$v")
    if command -v "php-fpm${v}" >/dev/null 2>&1 && ! "php-fpm${v}" -t >/dev/null 2>&1; then
        if [[ "$before" == "-" ]]; then rm -f "$f"; else cat "$before" > "$f" 2>/dev/null || rm -f "$f"; fi
        return 1
    fi
    systemctl restart "php${v}-fpm" 2>/dev/null
}

# cipi php opcache tune [<ver>] — the sizes for the RAM the server has now.
_opcache_tune_cmd() {
    local want="" a v list state before changed=0 mem str files by
    for a in "$@"; do
        case "$a" in
            --*) error "Unknown option '${a}' — cipi php opcache tune [<ver>]"; exit 1 ;;
            *) want="$a" ;;
        esac
    done
    if [[ -n "$want" ]]; then
        _opcache_ver_ok "$want" && [[ -d "${OPCACHE_PHP_ETC}/${want}/fpm/conf.d" ]] \
            || { error "PHP ${want} is not installed (cipi php list)"; exit 1; }
        list="$want"
    else
        list=$(opcache_versions)
        [[ -n "$list" ]] || { error "No PHP-FPM found under ${OPCACHE_PHP_ETC}"; exit 1; }
    fi
    read -r mem str files <<< "$(opcache_sizes_for "$(opcache_ram_mb)")"
    info "This server has $(opcache_ram_mb) MB of RAM: ${mem} MB of OPcache, ${str} MB of strings, ${files} files"
    for v in $list; do
        before=$(mktemp) || { error "No temporary file"; exit 1; }
        if [[ -f "$(opcache_file "$v")" ]]; then cat "$(opcache_file "$v")" > "$before"; else rm -f "$before"; before="-"; fi
        state=$(opcache_defaults_write "$v") || { [[ "$before" == "-" ]] || rm -f "$before"; error "PHP ${v}: could not write $(opcache_file "$v")"; exit 1; }
        if [[ "$state" != changed ]]; then
            [[ "$before" == "-" ]] || rm -f "$before"
            info "PHP ${v}: sized for this RAM already"
            continue
        fi
        if opcache_restart_fpm "$v" "$before"; then
            changed=$(( changed + 1 ))
            log_action "OPCACHE TUNED: php ${v} memory=${mem} strings=${str} files=${files}"
            success "PHP ${v}: OPcache sized for this server — PHP-FPM restarted"
        else
            error "PHP ${v}: PHP-FPM refused the configuration or did not restart — the file is as it was (php-fpm${v} -t)"
        fi
        [[ "$before" == "-" ]] || rm -f "$before"
        for a in $OPCACHE_SIZE_KEYS; do
            read -r _ by <<< "$(opcache_setting "$v" "$a")"
            [[ "$by" == ini ]] && echo -e "  ${DIM}${a} is set with cipi ini on PHP ${v} and stays: cipi ini unset ${a} --php=${v} gives it back to Cipi${NC}"
        done
    done
    return 0
}

opcache_command() {
    local sub="${1:-}"
    case "$sub" in
        tune|resize) shift; _opcache_tune_cmd "$@" ;;
        status|show) shift; _opcache_status_cmd "$@" ;;
        *)           _opcache_status_cmd "$@" ;;
    esac
}
