#!/bin/bash
#############################################
# Cipi — Software Bill of Materials of an app (cipi app sbom)
#
# What a release of an app is made of, read from the files its package
# managers left in it — never by running them, never from the network:
#
#   composer  vendor/composer/installed.json (what is installed), else
#             composer.lock — PHP: Laravel, Symfony, Bedrock and Radicle,
#             a custom app with a vendor/
#   cargo     Cargo.lock — Laravel Rust (the crates the binary was built from)
#   go        `go version -m bin/app` (the modules inside the binary that is
#             serving, and the Go it was built with), else go.mod
#   npm       package-lock.json — Node apps, and the frontend of any app
#   wordpress WordPress itself, its plugins and themes, from their headers
#             (a plugin Composer installed is listed once, under composer)
#
# The live release by default (`current`, `htdocs` for a custom app), or one
# kept in releases/ (--release=<name>): what was running on a given day.
#
#   --format=table      the components, by ecosystem (the default)
#   --format=cyclonedx  CycloneDX 1.6 JSON — what the EU Cyber Resilience Act
#                       and the CADA proposal call an SBOM, what Dependency-
#                       Track, OSV-Scanner and Grype read
#   --format=spdx       SPDX 2.3 JSON (ISO/IEC 5962)
#   --json              Cipi's own summary: app, release, commit, counts and
#                       one line per component (what the panel lists)
#   --dev               development dependencies too (left out by default:
#                       what a production release does not run)
#   --output=<file|dir> written there instead of standard output (root only:
#                       the panel API gets the document on standard output)
#
# Files in the app's home are the app's: read as the app user (app_read), so
# a lock file that is a symlink to a file of root's is "permission denied",
# not a file handed over. Nothing is changed anywhere.
#############################################

[[ -z "${SBOM_HOME_BASE:-}" ]] && SBOM_HOME_BASE="/home"
[[ -z "${SBOM_CDX_SPEC:-}" ]] && readonly SBOM_CDX_SPEC="1.6"
# Plugin and theme headers are in the first 8 KB of their file (WordPress
# reads no further either: get_file_data).
[[ -z "${SBOM_WP_HEADER_BYTES:-}" ]] && readonly SBOM_WP_HEADER_BYTES=8192

# ── Where the release is ─────────────────────────────────────

# <app> [release] → "<root>\t<release name>" of the code to read.
_sbom_root() {
    local app="$1" rel="${2:-}" home="${SBOM_HOME_BASE}/${1}" name
    if [[ -n "$rel" ]]; then
        [[ "$rel" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ && "$rel" != *..* ]] || return 2
        [[ -d "${home}/releases/${rel}" && ! -L "${home}/releases/${rel}" ]] || return 1
        printf '%s\t%s\n' "${home}/releases/${rel}" "$rel"
        return 0
    fi
    if [[ "$(app_get "$app" custom 2>/dev/null || true)" == "true" && -z "$(app_framework "$app")" ]]; then
        [[ -d "${home}/htdocs" ]] || return 1
        printf '%s\t%s\n' "${home}/htdocs" "htdocs"
        return 0
    fi
    [[ -L "${home}/current" ]] || return 1
    name=$(basename "$(readlink "${home}/current" 2>/dev/null)" 2>/dev/null || true)
    [[ -n "$name" && -d "${home}/releases/${name}" ]] || return 1
    printf '%s\t%s\n' "${home}/releases/${name}" "$name"
}

# The file's content, read as the app user; nothing (rc 1) when it is not
# there or not readable. -f is looked at without opening anything.
_sbom_read() {   # <app> <file>
    [[ -f "$2" ]] || return 1
    app_read "$1" "$2"
}

# ── Ecosystems ───────────────────────────────────────────────
# Each prints a JSON array of components in one shape:
#   {ecosystem, group, name, version, purl, cpe, licenses:[], hashes:[{alg,content}],
#    dev, source, type, slug}
# (empty strings, never null), or nothing when the ecosystem is not there.

# The purl's version: what is not unreserved is %-encoded (a "+build" of
# semver, a "/" of a dev branch).
_SBOM_JQ_DEFS='
def penc: tostring | @uri;
def lic: if type == "array" then map(tostring) elif type == "string" then [.] else [] end;
def s: if . == null then "" else tostring end;
'

_sbom_composer() {   # <app> <root> <with-dev true|false>
    local app="$1" root="$2" dev="$3" raw from
    if raw=$(_sbom_read "$app" "${root}/vendor/composer/installed.json") && [[ -n "$raw" ]]; then
        from=installed
    elif raw=$(_sbom_read "$app" "${root}/composer.lock") && [[ -n "$raw" ]]; then
        from=lock
    else
        return 0
    fi
    jq -c --arg from "$from" --argjson dev "$dev" "${_SBOM_JQ_DEFS}"'
        (if $from == "installed" then
            (if type == "array" then {packages: ., "dev-package-names": []} else . end) as $i
            | ($i["dev-package-names"] // []) as $devs
            | [$i.packages[]? | . + {__dev: (.name as $n | $devs | index($n) != null)}]
         else
            [(.packages // [])[] | . + {__dev: false}] + [(.["packages-dev"] // [])[] | . + {__dev: true}]
         end)
        | map(select($dev or (.__dev | not)))
        | map(select((.name // "") | test("^[a-z0-9]([_.-]?[a-z0-9]+)*/[a-z0-9](([_.]|-{1,2})?[a-z0-9]+)*$")))
        | map(
            (.name | split("/")) as $p
            | {ecosystem: "composer", group: $p[0], name: $p[1], version: (.version | s),
               purl: ("pkg:composer/" + $p[0] + "/" + $p[1] + "@" + (.version | s | penc)),
               cpe: "", licenses: (.license | lic),
               hashes: (if ((.dist.shasum // "") | test("^[0-9a-f]{40}$")) then [{alg: "SHA-1", content: .dist.shasum}] else [] end),
               dev: .__dev,
               source: ((.source.url // .dist.url // "") | s),
               vcs_ref: ((.source.reference // .dist.reference // "") | s),
               ref_type: (if (.source.url // "") != "" then "vcs" else "distribution" end),
               type: "library",
               package_type: ((.type // "library") | s),
               slug: ""}
          )' <<<"$raw" 2>/dev/null
}

# Cargo.lock is TOML; its [[package]] tables are flat enough for awk. A
# package with no "source" is one of the repository's own crates: the app.
_sbom_cargo() {   # <app> <root>
    local app="$1" root="$2" raw
    raw=$(_sbom_read "$app" "${root}/Cargo.lock") || return 0
    [[ -n "$raw" ]] || return 0
    awk '
        function flush() { if (n != "" && src != "") printf "%s\t%s\t%s\t%s\n", n, v, src, sum; n = v = src = sum = "" }
        /^\[\[package\]\]/ { flush(); next }
        /^\[/ { flush(); next }
        /^name = "/     { sub(/^name = "/, ""); sub(/"$/, ""); n = $0; next }
        /^version = "/  { sub(/^version = "/, ""); sub(/"$/, ""); v = $0; next }
        /^source = "/   { sub(/^source = "/, ""); sub(/"$/, ""); src = $0; next }
        /^checksum = "/ { sub(/^checksum = "/, ""); sub(/"$/, ""); sum = $0; next }
        END { flush() }' <<<"$raw" \
    | jq -R -s -c "${_SBOM_JQ_DEFS}"'
        split("\n") | map(select(length > 0) | split("\t"))
        | map(select(.[0] | test("^[A-Za-z0-9_-]{1,64}$")))
        | map({ecosystem: "cargo", group: "", name: .[0], version: .[1],
               purl: ("pkg:cargo/" + .[0] + "@" + (.[1] | penc)),
               cpe: "", licenses: [],
               hashes: (if (.[3] // "") | test("^[0-9a-f]{64}$") then [{alg: "SHA-256", content: .[3]}] else [] end),
               dev: false,
               source: (if .[2] | startswith("registry+https://github.com/rust-lang/crates.io-index") or startswith("sparse+https://index.crates.io")
                        then "https://crates.io/crates/" + .[0] else .[2] end),
               vcs_ref: (if .[2] | startswith("git+") then (.[2] | split("#") | .[1] // "") else "" end),
               ref_type: (if .[2] | startswith("git+") then "vcs" else "website" end),
               type: "library", package_type: "", slug: ""})' 2>/dev/null
}

# The binary that is serving says what it was built from (Go 1.18+ embeds
# it); go.mod is the fallback, for a release with no binary or no Go here.
_sbom_go() {   # <app> <root>
    local app="$1" root="$2" out="" raw gobin="${CIPI_GO_BIN:-/opt/cipi/go/bin}/go"
    if [[ -f "${root}/bin/app" && -x "$gobin" ]]; then
        out=$(app_as "$app" "$gobin" version -m -- "${root}/bin/app" 2>/dev/null < /dev/null || true)
    fi
    if [[ -n "$out" ]] && grep -qE $'^\t(dep|mod)\t' <<<"$out"; then
        # A dep replaced by another module is that module; replaced by a
        # folder (=> ../lib), it stays the module it was, said in a note.
        awk -F'\t' '
            NR == 1 { gv = $0; sub(/^.*: go/, "", gv); if (gv ~ /^[0-9]/) printf "stdlib\t%s\t\t\n", gv; next }
            $2 == "dep" { if (d != "") print d; dn = $3; d = $3 "\t" $4 "\t" $5 "\t"; next }
            $2 == "=>"  { if ($3 ~ /^[.\/]/) d = d "replaced by the folder " $3; else d = $3 "\t" $4 "\t" $5 "\treplaces " dn; next }
            END { if (d != "") print d }' <<<"$out" \
        | jq -R -s -c --arg via binary "${_SBOM_JQ_DEFS}"'
            split("\n") | map(select(length > 0) | split("\t"))
            | map(select(.[0] | test("^[A-Za-z0-9._~/-]{1,256}$")))
            | map({ecosystem: "go", group: "", name: .[0], version: (.[1] // ""),
                   purl: ("pkg:golang/" + .[0] + "@" + ((.[1] // "") | penc)),
                   cpe: "", licenses: [], hashes: [], dev: false,
                   source: (if .[0] == "stdlib" then "https://go.dev/dl/" else "https://pkg.go.dev/" + .[0] end),
                   vcs_ref: "", go_sum: (.[2] // ""), go_note: (.[3] // ""), via: $via, ref_type: "website",
                   type: (if .[0] == "stdlib" then "framework" else "library" end), package_type: "", slug: ""})' 2>/dev/null
        return 0
    fi
    raw=$(_sbom_read "$app" "${root}/go.mod") || return 0
    [[ -n "$raw" ]] || return 0
    awk '
        /^require[ \t]*\(/ { inb = 1; next }
        inb && /^\)/       { inb = 0; next }
        inb && NF >= 2     { ind = ($0 ~ /\/\/ *indirect/) ? "indirect" : "direct"; print $1 "\t" $2 "\t" ind; next }
        /^require[ \t]+[^( \t]/ { ind = ($0 ~ /\/\/ *indirect/) ? "indirect" : "direct"; print $2 "\t" $3 "\t" ind; next }
        /^go[ \t]+[0-9]/   { print "stdlib\t" $2 "\tgo.mod" }' <<<"$raw" \
    | jq -R -s -c --arg via go.mod "${_SBOM_JQ_DEFS}"'
        split("\n") | map(select(length > 0) | split("\t"))
        | map(select(.[0] | test("^[A-Za-z0-9._~/-]{1,256}$")))
        | map({ecosystem: "go", group: "", name: .[0], version: (.[1] // ""),
               purl: ("pkg:golang/" + .[0] + "@" + ((.[1] // "") | penc)),
               cpe: "", licenses: [], hashes: [], dev: false,
               source: (if .[0] == "stdlib" then "https://go.dev/dl/" else "https://pkg.go.dev/" + .[0] end),
               vcs_ref: "", go_sum: "", via: $via, direct: (.[2] == "direct"), ref_type: "website",
               type: (if .[0] == "stdlib" then "framework" else "library" end), package_type: "", slug: ""})' 2>/dev/null
}

# package-lock.json, lockfileVersion 1 (a tree) or 2 and 3 (a flat map).
_sbom_npm() {   # <app> <root> <with-dev true|false>
    local app="$1" root="$2" dev="$3" raw
    raw=$(_sbom_read "$app" "${root}/package-lock.json") || return 0
    [[ -n "$raw" ]] || return 0
    jq -c --argjson dev "$dev" "${_SBOM_JQ_DEFS}"'
        def tree: to_entries[] | ({name: .key} + (.value | {version, resolved, integrity, license, dev: (.dev // false)})),
                                 (.value.dependencies // {} | tree);
        def pname($n): if ($n | startswith("@")) then "%40" + ($n | ltrimstr("@")) else $n end;
        (if (.packages // null) != null then
            [.packages | to_entries[]
             | select(.key != "" and (.value.link // false | not))
             | {name: (.value.name // (.key | split("node_modules/") | last)),
                version: .value.version, resolved: .value.resolved, integrity: .value.integrity,
                license: .value.license, dev: ((.value.dev // false) or (.value.devOptional // false))}]
         else [(.dependencies // {}) | tree] end)
        | map(select((.version // "") != "" and ((.name // "") | test("^(@[A-Za-z0-9][A-Za-z0-9._~-]*/)?[A-Za-z0-9._~][A-Za-z0-9._~-]*$"))))
        | map(select($dev or (.dev | not)))
        | unique_by(.name + "@" + .version)
        | map({ecosystem: "npm",
               group: (if (.name | startswith("@")) then (.name | split("/")[0]) else "" end),
               name: (if (.name | startswith("@")) then (.name | split("/")[1]) else .name end),
               version: (.version | s),
               purl: ("pkg:npm/" + pname(.name) + "@" + (.version | s | penc)),
               cpe: "", licenses: (.license | lic), hashes: [],
               integrity: (.integrity | s), dev: .dev, source: (.resolved | s), vcs_ref: "", ref_type: "distribution",
               type: "library", package_type: "", slug: ""})' <<<"$raw" 2>/dev/null
}

# WordPress itself (wp-includes/version.php), and the plugins and themes in
# the release, from the headers WordPress reads. One the release does not
# carry — installed from the admin into a shared folder — is not in it.
_sbom_wordpress() {   # <app> <root>
    local app="$1" root="$2" docroot core content tsv
    [[ "$(app_framework "$app")" == "wordpress" ]] || return 0
    declare -f fw_wp_core_dir >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
    docroot=$(app_get "$app" docroot 2>/dev/null || true)
    core=$(fw_wp_core_dir "$docroot"); content=$(fw_wp_content_dir "$docroot")
    core="${root}${core:+/${core}}"; content="${root}/${content}"
    # One script as the app user: every file it opens is opened with its rights.
    tsv=$(app_sh "$app" '
        core="$1"; content="$2"; max="$3"
        hdr() { head -c "$max" -- "$1" 2>/dev/null | tr -d "\r" | sed -n "s/^[[:space:]/*#@]*$2:[[:space:]]*//Ip" | head -1 | cut -c1-120; }
        if [[ -f "${core}/wp-includes/version.php" ]]; then
            # $wp_version = '"'"'6.8.1'"'"'; → 6.8.1
            v=$(grep -m1 "^[[:space:]]*\$wp_version[[:space:]]*=" "${core}/wp-includes/version.php" | tr -cd "A-Za-z0-9.-" | sed "s/^wpversion//")
            [[ -n "$v" ]] && printf "core\twordpress\t%s\tGPL-2.0-or-later\n" "$v"
        fi
        shopt -s nullglob
        for f in "${content}"/plugins/*.php "${content}"/plugins/*/*.php "${content}"/mu-plugins/*.php; do
            n=$(hdr "$f" "Plugin Name") || true
            [[ -n "$n" ]] || continue
            d="${f%/*}"; kind=plugin
            [[ "$d" == */mu-plugins ]] && kind=mu-plugin
            if [[ "$d" == */plugins || "$d" == */mu-plugins ]]; then slug=$(basename "$f" .php); else slug=$(basename "$d"); fi
            printf "%s\t%s\t%s\t%s\n" "$kind" "$slug" "$(hdr "$f" Version)" "$(hdr "$f" License)"
        done
        for f in "${content}"/themes/*/style.css; do
            n=$(hdr "$f" "Theme Name") || true
            [[ -n "$n" ]] || continue
            printf "theme\t%s\t%s\t%s\n" "$(basename "${f%/*}")" "$(hdr "$f" Version)" "$(hdr "$f" License)"
        done' "$core" "$content" "$SBOM_WP_HEADER_BYTES" 2>/dev/null) || true
    [[ -n "$tsv" ]] || return 0
    jq -R -s -c "${_SBOM_JQ_DEFS}"'
        split("\n") | map(select(length > 0) | split("\t"))
        | map(select((.[1] // "") | test("^[A-Za-z0-9._-]{1,128}$")))
        | unique_by(.[0] + "/" + .[1])
        | map(.[2] = ((.[2] // "") | gsub("[^A-Za-z0-9._+~-]"; "")))
        | map(if .[0] == "core" then
                {ecosystem: "wordpress", group: "", name: "wordpress", version: .[2],
                 purl: "", cpe: (if .[2] != "" then "cpe:2.3:a:wordpress:wordpress:" + .[2] + ":*:*:*:*:*:*:*" else "" end),
                 licenses: ["GPL-2.0-or-later"], hashes: [], dev: false, source: "https://wordpress.org/",
                 vcs_ref: "", ref_type: "website", type: "framework", package_type: "wordpress-core", slug: "wordpress"}
              else
                {ecosystem: "wordpress", group: ("wordpress-" + .[0]), name: .[1], version: .[2], purl: "", cpe: "",
                 licenses: (if (.[3] // "") != "" then [.[3]] else [] end), hashes: [], dev: false,
                 source: (if .[0] == "plugin" then "https://wordpress.org/plugins/" + .[1] + "/"
                          elif .[0] == "theme" then "https://wordpress.org/themes/" + .[1] + "/" else "" end),
                 vcs_ref: "", ref_type: "website", type: "library", package_type: ("wordpress-" + .[0]), slug: .[1]}
              end)' <<<"$tsv" 2>/dev/null
}

# ── Collect ──────────────────────────────────────────────────

# <app> <with-dev> [release] → the collected JSON (what every format renders).
_sbom_collect() {
    local app="$1" dev="$2" rel="${3:-}" loc root name rc=0
    loc=$(_sbom_root "$app" "$rel") || rc=$?
    if (( rc != 0 )); then
        return $(( rc == 2 ? 3 : 2 ))
    fi
    IFS=$'\t' read -r root name <<<"$loc"
    local commit="" kind php="" composer="[]" cargo="[]" go="[]" npm="[]" wp="[]" c
    commit=$(_sbom_read "$app" "${root}/REVISION" 2>/dev/null | head -c 40 | tr -cd '0-9a-f' || true)
    if [[ -z "$commit" && "$name" == htdocs ]]; then
        commit=$(app_as "$app" git -C "$root" rev-parse HEAD 2>/dev/null < /dev/null | tr -cd '0-9a-f' | head -c 40 || true)
    fi
    kind=$(app_kind "$app")
    php=$(app_get "$app" php 2>/dev/null || true)
    c=$(_sbom_composer "$app" "$root" "$dev"); [[ -n "$c" ]] && composer="$c"
    c=$(_sbom_cargo "$app" "$root");          [[ -n "$c" ]] && cargo="$c"
    c=$(_sbom_go "$app" "$root");             [[ -n "$c" ]] && go="$c"
    c=$(_sbom_npm "$app" "$root" "$dev");     [[ -n "$c" ]] && npm="$c"
    c=$(_sbom_wordpress "$app" "$root");      [[ -n "$c" ]] && wp="$c"

    local -a srcs=()
    [[ -f "${root}/vendor/composer/installed.json" ]] && srcs+=("vendor/composer/installed.json")
    [[ ! -f "${root}/vendor/composer/installed.json" && -f "${root}/composer.lock" ]] && srcs+=("composer.lock")
    [[ -f "${root}/Cargo.lock" ]] && srcs+=("Cargo.lock")
    [[ "$go" != "[]" ]] && srcs+=("$(jq -r 'first(.[] | .via) // "go.mod"' <<<"$go" | sed 's|^binary$|bin/app (go version -m)|')")
    [[ -f "${root}/package-lock.json" ]] && srcs+=("package-lock.json")
    [[ "$wp" != "[]" ]] && srcs+=("WordPress headers")
    local -a warns=()
    [[ -f "${root}/composer.json" && ! -f "${root}/composer.lock" && ! -f "${root}/vendor/composer/installed.json" ]] \
        && warns+=("composer.json without composer.lock or vendor/: the PHP dependencies cannot be listed — commit composer.lock")
    [[ -f "${root}/Cargo.toml" && ! -f "${root}/Cargo.lock" ]] \
        && warns+=("Cargo.toml without Cargo.lock: commit Cargo.lock (cargo build --locked)")
    [[ -f "${root}/package.json" && ! -f "${root}/package-lock.json" ]] \
        && { [[ -f "${root}/yarn.lock" || -f "${root}/pnpm-lock.yaml" || -f "${root}/bun.lockb" || -f "${root}/bun.lock" ]] \
             && warns+=("yarn, pnpm and bun lock files are not read: only package-lock.json") \
             || warns+=("package.json without package-lock.json: the JavaScript dependencies cannot be listed"); }
    [[ "$go" != "[]" && "$(jq -r 'first(.[] | .via) // ""' <<<"$go")" == "go.mod" && "$kind" == "laravel-go" ]] \
        && warns+=("Go modules from go.mod: the versions the binary was built with were not readable (no bin/app, or no Go on the server)")

    local srcs_json="[]" warns_json="[]"
    (( ${#srcs[@]} ))  && srcs_json=$(printf '%s\n' "${srcs[@]}" | jq -R . | jq -sc .)
    (( ${#warns[@]} )) && warns_json=$(printf '%s\n' "${warns[@]}" | jq -R . | jq -sc .)

    # A WordPress plugin or theme Composer installed (wpackagist, Bedrock) is
    # listed once: as the Composer package.
    jq -n -c \
        --arg app "$app" --arg kind "$kind" --arg release "$name" --arg commit "$commit" \
        --arg php "$php" --arg domain "$(app_get "$app" domain 2>/dev/null || true)" \
        --arg repo "$(app_get "$app" repository 2>/dev/null | sed -E 's#^(https?://)[^/@]*@#\1#' || true)" \
        --arg branch "$(app_get "$app" branch 2>/dev/null || true)" \
        --arg host "$(hostname -f 2>/dev/null || hostname)" \
        --arg cipi "${CIPI_VERSION:-unknown}" --arg at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
        --argjson dev "$dev" \
        --argjson composer "$composer" --argjson cargo "$cargo" --argjson go "$go" \
        --argjson npm "$npm" --argjson wp "$wp" \
        --argjson sources "$srcs_json" --argjson warnings "$warns_json" '
        ([$composer[] | select(.package_type | startswith("wordpress-")) | .name]) as $wpc
        | ($wp | map(select(.package_type == "wordpress-core" or ((.slug) as $s | $wpc | index($s) | not)))) as $wp2
        | ($composer + $cargo + $go + $npm + $wp2) as $all
        | {app: $app, kind: $kind, release: $release, commit: $commit, branch: $branch,
           repository: $repo, domain: $domain, php: $php, host: $host,
           generated_at: $at, generator: ("cipi " + $cipi), include_dev: $dev,
           sources: $sources, warnings: $warnings,
           counts: ($all | group_by(.ecosystem) | map({key: .[0].ecosystem, value: length}) | from_entries),
           total: ($all | length),
           components: $all}'
}

# ── Formats ──────────────────────────────────────────────────

_sbom_uuid() {
    cat /proc/sys/kernel/random/uuid 2>/dev/null \
        || od -An -N16 -tx1 /dev/urandom | tr -d ' \n' | sed -E 's/^(.{8})(.{4}).(.{3}).(.{3})(.{12})$/\1-\2-4\3-a\4-\5/'
}

# A license list → CycloneDX "licenses": one SPDX expression when every name
# looks like an SPDX identifier (Composer's list means "or"), else names.
_SBOM_JQ_CDX='
def spdxish: test("^[A-Za-z0-9][A-Za-z0-9.+-]*$");
def cdxlic: if length == 0 then null
            elif all(.[]; spdxish) then [{expression: (if length == 1 then .[0] else "(" + join(" OR ") + ")" end)}]
            else map({license: {name: .}}) end;
def prop($n; $v): if ($v // "") == "" then empty else {name: $n, value: ($v | tostring)} end;
def ref: if .purl != "" then .purl else (.ecosystem + ":" + (if .group != "" then .group + "/" else "" end) + .name + "@" + .version) end;
'

_sbom_cyclonedx() {   # <collected json>
    jq --arg serial "urn:uuid:$(_sbom_uuid)" --arg spec "$SBOM_CDX_SPEC" "${_SBOM_JQ_CDX}"'
        . as $c
        | ("app:" + .app) as $root
        | {bomFormat: "CycloneDX", specVersion: $spec, serialNumber: $serial, version: 1,
           metadata: {
             timestamp: .generated_at,
             tools: {components: [{type: "application", author: "Cipi", name: "cipi",
                                   version: (.generator | ltrimstr("cipi ")),
                                   externalReferences: [{type: "website", url: "https://cipi.sh"}]}]},
             component: ({type: "application", "bom-ref": $root, name: .app,
                          version: (if .commit != "" then .commit[0:12] else .release end),
                          properties: [prop("cipi:release"; .release), prop("cipi:commit"; .commit),
                                       prop("cipi:kind"; .kind), prop("cipi:branch"; .branch),
                                       prop("cipi:domain"; .domain)]}
                         + (if .repository != "" then {externalReferences: [{type: "vcs", url: .repository}]} else {} end)),
             properties: [prop("cipi:host"; .host), prop("cipi:php"; .php),
                          prop("cipi:include-dev"; (.include_dev | tostring)),
                          (.sources[] | {name: "cipi:source", value: .}),
                          (.warnings[] | {name: "cipi:warning", value: .})]
           },
           components: [.components[] | (
             {type: .type, "bom-ref": ref, name: .name, version: .version,
              scope: (if .dev then "optional" else "required" end)}
             + (if .group != "" then {group: .group} else {} end)
             + (if .purl != "" then {purl: .purl} else {} end)
             + (if .cpe != "" then {cpe: .cpe} else {} end)
             + ((.licenses | cdxlic) as $l | if $l == null then {} else {licenses: $l} end)
             + (if (.hashes | length) > 0 then {hashes: .hashes} else {} end)
             + (if .source != "" and (.source | test("^https?://")) then
                   {externalReferences: [{type: (.ref_type // "website"), url: .source}]}
                else {} end)
             + {properties: [{name: "cipi:ecosystem", value: .ecosystem},
                             prop("cipi:package-type"; .package_type), prop("cipi:vcs-ref"; .vcs_ref),
                             prop("cipi:npm-integrity"; .integrity), prop("cipi:go-sum"; .go_sum), prop("cipi:go-replace"; .go_note),
                             prop("cipi:source"; (if (.source | test("^https?://")) then "" else .source end))]}
           )] | unique_by(."bom-ref"),
           dependencies: [{ref: $root, dependsOn: [.components[] | ref] | unique}]
          }' <<<"$1"
}

_sbom_spdx() {   # <collected json>
    local ns
    ns="https://cipi.sh/spdx/$(hostname -s 2>/dev/null || hostname)/$(jq -r .app <<<"$1")/$(_sbom_uuid)"
    jq --arg ns "$ns" '
        def spdxish: test("^[A-Za-z0-9][A-Za-z0-9.+-]*$");
        def declared: if (.licenses | length) == 0 then "NOASSERTION"
                      elif all(.licenses[]; spdxish) then (if (.licenses | length) == 1 then .licenses[0] else "(" + (.licenses | join(" OR ")) + ")" end)
                      else "NOASSERTION" end;
        def sid($i): "SPDXRef-Package-" + .ecosystem + "-" + ($i | tostring);
        . as $c
        | [.components | to_entries[] | .value + {__i: .key}] as $pk
        | {spdxVersion: "SPDX-2.3", dataLicense: "CC0-1.0", SPDXID: "SPDXRef-DOCUMENT",
           name: (.app + "-" + .release), documentNamespace: $ns,
           creationInfo: {created: .generated_at, creators: ["Tool: " + (.generator | gsub(" "; "-"))],
                          comment: ("Release " + .release + (if .commit != "" then " (commit " + .commit + ")" else "" end) + " of " + .app + " on " + .host
                                    + (if (.warnings | length) > 0 then ". " + (.warnings | join(". ")) else "" end))},
           packages: ([{name: .app, SPDXID: "SPDXRef-App",
                        versionInfo: (if .commit != "" then .commit else .release end),
                        downloadLocation: (if .repository != "" then .repository else "NOASSERTION" end),
                        filesAnalyzed: false, licenseConcluded: "NOASSERTION", licenseDeclared: "NOASSERTION",
                        copyrightText: "NOASSERTION", primaryPackagePurpose: "APPLICATION"}]
                     + [$pk[] | {name: (if .group != "" and (.group | startswith("wordpress-") | not) then .group + "/" + .name else .name end),
                                 SPDXID: sid(.__i), versionInfo: .version,
                                 downloadLocation: (if .source != "" and (.source | test("^https?://")) then .source else "NOASSERTION" end),
                                 filesAnalyzed: false, licenseConcluded: "NOASSERTION", licenseDeclared: declared,
                                 copyrightText: "NOASSERTION",
                                 primaryPackagePurpose: (if .type == "framework" then "FRAMEWORK" else "LIBRARY" end)}
                                + (if .purl != "" or .cpe != "" then {externalRefs: (
                                       (if .purl != "" then [{referenceCategory: "PACKAGE-MANAGER", referenceType: "purl", referenceLocator: .purl}] else [] end)
                                       + (if .cpe != "" then [{referenceCategory: "SECURITY", referenceType: "cpe23Type", referenceLocator: .cpe}] else [] end))}
                                   else {} end)
                                + (if (.hashes | length) > 0 then {checksums: [.hashes[] | {algorithm: (.alg | gsub("-"; "")), checksumValue: .content}]} else {} end)]),
           relationships: ([{spdxElementId: "SPDXRef-DOCUMENT", relationshipType: "DESCRIBES", relatedSpdxElement: "SPDXRef-App"}]
                           + [$pk[] | if .dev
                                      then {spdxElementId: sid(.__i), relationshipType: "DEV_DEPENDENCY_OF", relatedSpdxElement: "SPDXRef-App"}
                                      else {spdxElementId: "SPDXRef-App", relationshipType: "DEPENDS_ON", relatedSpdxElement: sid(.__i)} end])
          }' <<<"$1"
}

_sbom_print_table() {   # <collected json>
    local c="$1"
    echo -e "\n${BOLD}SBOM${NC} ${DIM}— $(jq -r '.app' <<<"$c"), release $(jq -r '.release' <<<"$c")$(jq -r 'if .commit != "" then " (" + .commit[0:12] + ")" else "" end' <<<"$c")${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    if [[ "$(jq '.total' <<<"$c")" -eq 0 ]]; then
        echo -e "  ${DIM}No dependency manifest found in the release.${NC}"
    else
        local eco
        for eco in composer cargo go npm wordpress; do
            [[ "$(jq --arg e "$eco" '[.components[] | select(.ecosystem == $e)] | length' <<<"$c")" -gt 0 ]] || continue
            echo -e "\n  ${YELLOW}${eco}${NC}"
            jq -r --arg e "$eco" '
                [.components[] | select(.ecosystem == $e)] | sort_by((.group + "/" + .name) | ascii_downcase)[]
                | [(if .group != "" and (.group | startswith("wordpress-") | not) then .group + "/" + .name
                    elif .group != "" then .name + " (" + (.group | ltrimstr("wordpress-")) + ")" else .name end),
                   (if .version == "" then "?" else .version end),
                   (if (.licenses | length) > 0 then .licenses | join(" OR ") else "-" end),
                   (if .dev then "dev" else "" end)]
                | @tsv' <<<"$c" \
            | awk -F'\t' '{ printf "    %-48s %-20s %-24s %s\n", substr($1, 1, 48), substr($2, 1, 20), substr($3, 1, 24), $4 }'
        done
    fi
    echo ""
    jq -r '"  \(.total) component(s)" + (if (.counts | length) > 0 then " — " + (.counts | to_entries | map("\(.key) \(.value)") | join(", ")) else "" end)' <<<"$c"
    jq -r 'if (.sources | length) > 0 then "  Read from: " + (.sources | join(", ")) else empty end' <<<"$c"
    jq -r '.warnings[] | "  ! " + .' <<<"$c" | while IFS= read -r l; do echo -e "${YELLOW}${l}${NC}"; done
    echo -e "  ${DIM}CycloneDX: --format=cyclonedx · SPDX: --format=spdx · dev dependencies: --dev${NC}\n"
}

# Cipi's own summary (--json): the panel's list. No hashes, no integrity.
_sbom_summary() {   # <collected json>
    jq '{app, kind, release, commit, branch, generated_at, generator, include_dev, sources, warnings, counts, total,
         components: [.components[] | {ecosystem, group, name, version, purl, licenses, dev}]}' <<<"$1"
}

# ── Command ──────────────────────────────────────────────────

app_sbom() {
    local app="${1:-}"; shift || true
    local usage="Usage: cipi app sbom <app> [--format=table|cyclonedx|spdx] [--json] [--dev] [--release=<name>] [--output=<file|dir>]"
    [[ -n "$app" && "$app" != --* ]] || { error "$usage"; exit 1; }
    app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    parse_args "$@"
    local fmt="${ARG_format:-table}" dev=false out="${ARG_output:-}"
    [[ "${ARG_json:-}" == "true" ]] && fmt=json
    [[ "${ARG_dev:-}" == "true" ]] && dev=true
    case "$fmt" in
        table|json) ;;
        cyclonedx|cdx) fmt=cyclonedx ;;
        spdx) ;;
        *) error "--format: table, cyclonedx or spdx"; exit 1 ;;
    esac
    if [[ -n "$out" ]]; then
        # Root writes where root is told: the panel API (www-data through sudo) is not root.
        [[ "${SUDO_USER:-}" == "www-data" ]] && { error "--output is the server's: the panel gets the document on standard output"; exit 1; }
        [[ "$out" == /* ]] || { error "--output must be an absolute path"; exit 1; }
        [[ "$fmt" == table ]] && fmt=cyclonedx
    fi

    local collected rc=0
    collected=$(_sbom_collect "$app" "$dev" "${ARG_release:-}") || rc=$?
    case "$rc" in
        0) ;;
        3) error "--release: a release name of ${SBOM_HOME_BASE}/${app}/releases (cipi deploy ${app} --releases)"; exit 1 ;;
        *) if [[ -n "${ARG_release:-}" ]]; then error "'${app}' has no release '${ARG_release}' on this server"
           else error "'${app}' has no live release yet — deploy it first: cipi deploy ${app}"; fi
           exit 1 ;;
    esac
    [[ -n "$collected" ]] || { error "The SBOM of '${app}' could not be built"; exit 1; }

    local doc ext
    case "$fmt" in
        table)     _sbom_print_table "$collected"; return 0 ;;
        json)      doc=$(_sbom_summary "$collected"); ext="sbom.json" ;;
        cyclonedx) doc=$(_sbom_cyclonedx "$collected"); ext="cdx.json" ;;
        spdx)      doc=$(_sbom_spdx "$collected"); ext="spdx.json" ;;
    esac
    [[ -n "$doc" ]] || { error "The SBOM of '${app}' could not be rendered"; exit 1; }

    if [[ -z "$out" ]]; then
        printf '%s\n' "$doc"
        return 0
    fi
    local release; release=$(jq -r '.release' <<<"$collected")
    if [[ -d "$out" ]]; then
        out="${out%/}/${app}-${release}.${ext}"
    elif [[ ! -d "$(dirname -- "$out")" ]]; then
        error "--output: there is no folder $(dirname -- "$out")"; exit 1
    fi
    local owner
    if owner=$(app_of_path "$out"); then
        printf '%s\n' "$doc" | app_write "$owner" "$out" 644 || { error "Cannot write ${out}"; exit 1; }
    else
        ( umask 022; printf '%s\n' "$doc" > "$out" ) || { error "Cannot write ${out}"; exit 1; }
    fi
    log_action "APP SBOM: ${app} release=${release} format=${fmt} output=${out}"
    success "SBOM of '${app}' (${fmt}, $(jq -r '.total' <<<"$collected") components): ${out}"
}
