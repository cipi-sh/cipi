#!/bin/bash
# Stands in for the engines in tests/verify-secscan.sh. Linked as trivy,
# gitleaks, nuclei, wpscan, nikto, semgrep, zap.sh, composer and wp, it writes
# — where that engine was told to — a report in that engine's own format,
# taken from ../stub/<name>.out beside the link. ../stub/<name>.fail makes it
# fail without a report; every call is written to ../stub/calls.log.
me=$(basename "$0")
stub="$(dirname "$0")/../stub"
printf '%s %s\n' "$me" "$*" >> "${stub}/calls.log"
[[ -f "${stub}/${me}.fail" ]] && { echo "${me}: it broke" >&2; exit 1; }

out=""; prev=""; templates=""; update=false
for a in "$@"; do
    case "$prev" in --output|-o|-output|--report-path|-quickout) out="$a" ;; -ud) templates="$a" ;; esac
    [[ "$a" == "-ut" || "$a" == "--update" ]] && update=true
    prev="$a"
done

case "$me" in
    nuclei)
        if [[ "$update" == true ]]; then mkdir -p "$templates/http"; exit 0; fi
        [[ -n "$out" && -f "${stub}/nuclei.out" ]] && cat "${stub}/nuclei.out" > "$out"
        exit 0 ;;
    wpscan)
        [[ "$update" == true ]] && exit 0
        [[ -n "$out" && -f "${stub}/wpscan.out" ]] && cat "${stub}/wpscan.out" > "$out"
        exit 0 ;;
    composer)
        [[ -f "${stub}/composer.out" ]] && cat "${stub}/composer.out"
        exit 1 ;;   # composer audit: 1 when it has advisories to tell
    wp)
        case " $* " in
            *" core check-update "*) cat "${stub}/wp-core.out" 2>/dev/null ;;
            *" plugin list "*)       cat "${stub}/wp-plugin.out" 2>/dev/null ;;
            *" theme list "*)        cat "${stub}/wp-theme.out" 2>/dev/null ;;
        esac
        exit 0 ;;
    *)
        [[ -n "$out" && -f "${stub}/${me}.out" ]] && cat "${stub}/${me}.out" > "$out"
        exit 0 ;;
esac
