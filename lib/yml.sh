#!/bin/bash
#############################################
# Cipi — cipi.yml (declarative app configuration)
#
# An app can carry a `cipi.yml` in its repository describing the state it
# expects on the server: domain aliases, the www redirect, HTTP basic auth,
# redirects and prefix proxies, search, PHP version and settings, its extra
# databases, its queue workers, the branch it deploys and its backup strategy.
# `cipi yml apply` reconciles the server with that file, so the configuration
# travels with the code instead of living only in someone's shell history.
#
# One repository, several apps: each app has an environment label (`cipi app
# create --env`, production by default) and reads `cipi-<env>.yml` before
# `cipi.yml`, so a staging app and a production app deployed from the same
# repository each find their own file. The server picks the file; the file
# never picks the app.
#
# The file arrives over git, which means anyone who can commit controls it.
# That shapes every design decision here:
#
#   * It can only *configure* an app that already exists. Creating, renaming,
#     deleting apps and users stays a root-only, out-of-band operation.
#   * Databases and backup profiles it declares must live in the app's own
#     namespace, so one repository can never touch another app's data.
#   * Nothing in the schema carries a free-form shell command. `deploy.post`
#     runs a fixed, allowlisted set of runners (artisan, npm, composer, …)
#     with strictly validated arguments after each deploy, once the release
#     is already live. `deploy.node_build` is the Laravel asset build (the
#     same command as `cipi app deploy-config --node-build`): one of
#     node/npm/npx/pnpm/yarn/bun, no pipes, redirects or substitutions, and
#     it runs inside the recipe, before the release goes live.
#   * The parser implements a small YAML subset and refuses anchors, aliases,
#     tags, merge keys, block scalars and flow mappings outright.
#   * Applying is opt-in per app (`cipi yml auto <app> on`) and otherwise
#     manual; a plan can always be inspected before anything changes.
#############################################

# The time of a notification is common.sh's (and follows `cipi notification
# timezone`); loaded on its own, this file still has a clock.
declare -f notify_now >/dev/null 2>&1 || notify_now() { date "$@" '+%Y-%m-%d %H:%M:%S %Z'; }

yml_command() {
    local sub="${1:-}"; shift||true
    case "$sub" in
        validate|check) _yml_validate_cmd "$@" ;;
        plan|diff)      _yml_plan_cmd "$@" ;;
        apply)          _yml_apply_cmd "$@" ;;
        auto)           _yml_auto_cmd "$@" ;;
        post-deploy|postdeploy) _yml_post_deploy_cmd "$@" ;;
        node-sync)      _yml_node_sync_cmd "$@" ;;
        generate|dump)  _yml_generate "$@" ;;
        example|sample) _yml_example "$@" ;;
        *) error "Use: validate plan apply auto post-deploy generate example"; exit 1 ;;
    esac
}

# The app's environment label (cipi app create --env; production when unset).
# Root reads apps.json. The post-deploy runner runs as the app user, who
# cannot, and reads CIPI_ENV from the app's shared/.env instead — the same
# value, kept in step by create, edit, clone, sync and migration 5.8.0. A
# label that is not a plain lowercase word is ignored, never used as a path.
# The two clocks of a deploy (common.sh), or their defaults where this file is
# loaded on its own.
_yml_deploy_timeout() {   # <app> <build|step>
    if declare -f deploy_timeout_get >/dev/null 2>&1; then deploy_timeout_get "$1" "$2"; return; fi
    [[ "$2" == build ]] && echo 1800 || echo 300
}

_yml_env_label() {
    local app="$1" e=""
    if [[ "$(id -u)" -eq 0 ]] && declare -f app_get >/dev/null 2>&1; then
        e=$(app_get "$app" env 2>/dev/null || true)
    else
        e=$(sed -n 's/^CIPI_ENV=//p' "/home/${app}/shared/.env" 2>/dev/null | head -1 | tr -d "\"' \r")
    fi
    [[ "$e" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]] && echo "$e" || echo production
}

# The file names read in one directory, in order: the environment's own file
# first (cipi-<env>.yml, cipi-<env>.yaml), then the plain one. $1 = env label.
_yml_names_for_env() {
    printf 'cipi-%s.yml\ncipi-%s.yaml\ncipi.yml\ncipi.yaml\n' "$1" "$1"
}

# Every path looked at, in order: the live release, a custom app's htdocs/
# (that tree *is* the document root), then shared/ — the environment's file
# before the plain one in each. A custom app released by a Deployer of its own
# has its live release in htdocs/current (#682): looked at where that is a link,
# after htdocs/ itself, whose cipi.yml was the one before.
_yml_candidates() {
    local app="$1" env dir name
    env=$(_yml_env_label "$app")
    local dirs=(current htdocs shared)
    [[ -L "/home/${app}/htdocs/current" ]] && dirs=(current htdocs htdocs/current shared)
    for dir in "${dirs[@]}"; do
        while IFS= read -r name; do
            echo "/home/${app}/${dir}/${name}"
        done < <(_yml_names_for_env "$env")
    done
}

_yml_find_file() {
    local app="$1" f
    while IFS= read -r f; do
        [[ -f "$f" ]] && { echo "$f"; return 0; }
    done < <(_yml_candidates "$app")
    return 1
}

# The name to commit for a label: production keeps the plain cipi.yml, any
# other environment gets its own file, read before cipi.yml.
_yml_default_name() {
    [[ "${1:-production}" == "production" ]] && echo "cipi.yml" || echo "cipi-${1}.yml"
}

# Parse + validate, printing the validator's JSON result on stdout.
_yml_parse() {
    local file="$1" app="$2"
    command -v python3 >/dev/null 2>&1 || {
        echo '{"ok":false,"errors":["python3 is required to read cipi.yml"],"warnings":[]}'
        return 1
    }
    # A file in an app's home is read as that app's user and parsed from a
    # copy: the parser quotes lines back in its errors, and cipi.yml as a
    # symlink — in a release, where the app user puts it — would have shown
    # any file of the server to whoever runs plan or apply: the panel, or the
    # app user itself through `sudo cipi yml apply <app> --yes --auto`.
    local _yp_owner="" _yp_copy="" _yp_rc=0
    if [[ "${EUID:-$(id -u)}" -eq 0 && "$file" =~ ^/home/([a-z][a-z0-9]{2,31})/ ]]; then
        _yp_owner="${BASH_REMATCH[1]}"
        if id "$_yp_owner" &>/dev/null && declare -f app_as >/dev/null 2>&1; then
            _yp_copy=$(mktemp) || return 1
            if ! app_as "$_yp_owner" cat -- "$file" > "$_yp_copy" 2>/dev/null < /dev/null; then
                rm -f "$_yp_copy"
                # The parser's own words for a file that is not there; anything
                # else the app user cannot read is not read for it.
                if [[ ! -e "$file" && ! -L "$file" ]]; then
                    jq -nc --arg f "$file" '{ok: false, errors: ["cannot read \($f): [Errno 2] No such file or directory: \u0027\($f)\u0027"], warnings: []}'
                else
                    jq -nc --arg f "$file" '{ok: false, errors: ["cannot read \($f): not readable by the app user"], warnings: []}'
                fi
                return 2
            fi
        fi
    fi
    # What a pool may have on this server (fpm_children_cap, common.sh): the
    # validator's bound for app.limits.fpm_max_children. 50 where that is not
    # loaded — the bound it had everywhere.
    local _yp_cap=50
    if declare -f fpm_children_cap >/dev/null 2>&1; then _yp_cap=$(fpm_children_cap 2>/dev/null || echo 50); fi
    CIPI_FPM_CHILDREN_CAP="$_yp_cap" python3 - "${_yp_copy:-$file}" "$app" <<'CIPIYAMLPY'
#!/usr/bin/env python3
"""Cipi — cipi.yml parser and validator.

Parses a deliberately small YAML subset and validates it against Cipi's
schema, emitting JSON on stdout:

    {"ok": true,  "data": {...}, "warnings": [...]}
    {"ok": false, "errors": ["line 12: ..."], "warnings": [...]}

The file arrives over git, so anyone who can commit to the repository controls
its contents. Everything is therefore fail-closed: an unknown key, an
unsupported YAML construct or a value outside its allowed set is an error, not
something to skip. The parser implements no anchors, aliases, tags, merge keys
or block scalars at all, so those cannot be smuggled in.

Usage: yamlval.py <file> <app-name>
"""

import json
import os
import re
import sys

MAX_BYTES = 65536
MAX_LINES = 2000
MAX_DEPTH = 6
MAX_SEQ = 200

PHP_VERSIONS = {"8.3", "8.4", "8.5", "8.6"}
ENGINES = {"mariadb", "pgsql"}
SCOPES = {"all", "files", "db"}
DESTINATIONS = {"local", "s3"}

# Mirrors the settable catalog in lib/ini.sh. Server-wide keys are not
# reachable from a project file at all — only per-app overrides.
INI_KEYS = {
    "memory_limit", "upload_max_filesize", "post_max_size",
    "max_execution_time", "max_input_time", "max_input_vars",
    "max_file_uploads", "default_socket_timeout", "date.timezone",
    "display_errors", "log_errors", "output_buffering",
    "zlib.output_compression", "session.gc_maxlifetime",
    "realpath_cache_size", "realpath_cache_ttl", "expose_php",
    "opcache.enable", "opcache.enable_cli", "opcache.memory_consumption",
    "opcache.interned_strings_buffer", "opcache.max_accelerated_files",
    "opcache.validate_timestamps", "opcache.revalidate_freq",
    "opcache.jit", "opcache.jit_buffer_size",
}

SIZE_RE = re.compile(r"^(-1|[0-9]+[KkMmGg]?)$")
DOMAIN_RE = re.compile(
    r"^(\*\.)?[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?"
    r"(\.[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*\.[a-zA-Z]{2,}$"
)
DB_NAME_RE = re.compile(r"^[a-z][a-z0-9_]{1,63}$")
# aws: (lib/aws.sh) — the SES domain, and the S3 prefixes anyone may read.
AWS_DOMAIN_RE = re.compile(r"^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$")
AWS_PREFIX_RE = re.compile(r"^[a-z0-9][a-z0-9._/-]{0,126}/$")
AWS_DB_CLASS_RE = re.compile(r"^db\.[a-z0-9]+\.[a-z0-9]+$")
AWS_CACHE_CLASS_RE = re.compile(r"^cache\.[a-z0-9]+\.[a-z0-9]+$")
AWS_QUEUE_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,35}$")
QUEUE_RE = re.compile(r"^[a-zA-Z0-9_-]{1,64}$")
PROFILE_RE = re.compile(r"^[a-z][a-z0-9-]{1,31}$")
EVERY_RE = re.compile(r"^([0-9]+)([mhd])$")
# Only a plain space between fields: \s would also accept a newline or a tab,
# and the expression is written as is into a crontab line, where a newline
# splits it in two. Checked with fullmatch(), hence no anchors.
CRON_RE = re.compile(r"[0-9*/, -]+")
GLOB_RE = re.compile(r"^[a-zA-Z0-9_.*?\[\]-]{1,64}$")
# Deliberately narrow: scheme, host, optional port, optional path. No user
# info, no query string, no fragment, and no character that could confuse the
# shell or a downstream curl invocation.
URL_RE = re.compile(r"^https?://[A-Za-z0-9.-]{1,253}(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]{0,200})?$")
TABLE_GLOB_RE = re.compile(r"^[a-zA-Z0-9_.*?\[\]-]{1,128}$")
# A tar exclusion pattern relative to the app (storage/app/uploads, *.mp4):
# never absolute, never one that leaves the whole app out.
EXCL_PATH_RE = re.compile(r"^(?!/)[A-Za-z0-9._*?/@+ \[\]-]{1,255}$")
EXCL_PATH_WHOLE = frozenset({"*", "*/", "shared", "htdocs"})
POST_RUNNERS = frozenset({"artisan", "npm", "npx", "yarn", "pnpm", "composer", "php", "node"})
ARTISAN_CMD_RE = re.compile(r"^[a-zA-Z0-9:_-]+$")
POST_ARG_RE = re.compile(r"^[a-zA-Z0-9_@./:=+-]{1,256}$")
REL_SCRIPT_RE = re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9_./-]{0,200}$")
MAX_POST_STEPS = 20
MAX_POST_ARGS = 32
NPM_FORBIDDEN = frozenset({"explore", "init", "login", "adduser", "edit"})
# Mirrors the charsets in lib/routes.sh: no quotes, '$', ';', braces or
# whitespace, so a rule can never inject nginx directives. routes.sh validates
# again (loops, collisions, reserved paths, upstream checks) at plan time.
ROUTE_PATH_RE = re.compile(r"^/[A-Za-z0-9._~/+@:,=-]*$")
ROUTE_TARGET_PATH_RE = re.compile(r"^/[A-Za-z0-9._~%/+@:,=-]*([?][A-Za-z0-9._~%/+@:,=&-]*)?$")
ROUTE_URL_RE = re.compile(
    r"^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?(/[A-Za-z0-9._~%/+@:,=&?#!-]*)?$")
ROUTE_UPSTREAM_RE = re.compile(
    r"^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?(/[A-Za-z0-9._~%/+-]*)?$")
REDIRECT_CODES = {301, 302, 307, 308}
MAX_REDIRECTS = 100
MAX_PROXIES = 20
WWW_MODES = {"to-root", "from-root", "none"}
BASICAUTH_USER_RE = re.compile(r"^[A-Za-z0-9._-]{1,64}$")
# Only hashes that are expensive to brute-force may live in a repository:
# bcrypt (cost 10+) and SHA-512 crypt. apr1/MD5 and plain SHA are refused.
BCRYPT_RE = re.compile(r"^\$2[aby]\$([0-9]{2})\$[./A-Za-z0-9]{53}$")
SHA512CRYPT_RE = re.compile(r"^\$6\$(rounds=[0-9]{4,9}\$)?[./A-Za-z0-9]{1,16}\$[./A-Za-z0-9]{86}$")
MAX_BASICAUTH_USERS = 20
# Mirrors lib/node.sh (_node_valid_*, _validate_node_build_cmd). Bash checks
# again when the section is resolved at deploy time.
NODE_FRAMEWORKS = {"next", "nuxt", "sveltekit", "astro", "remix", "vite"}
NODE_MODES = {"spa", "static", "ssr"}
NODE_RUNNERS = {"node", "npm", "npx", "pnpm", "yarn", "bun"}
NODE_BUILD_RE = re.compile(r"""^[a-zA-Z0-9_./= :&;'"-]+$""")
NODE_ARG_RE = re.compile(r"^[A-Za-z0-9@._/:=+-]+$")
NODE_OUTPUT_RE = re.compile(r"^[A-Za-z0-9_.][A-Za-z0-9._/-]{0,120}$")
NODE_HEALTH_RE = re.compile(r"^/[A-Za-z0-9._~/-]{0,200}$")
COMPOSER_FORBIDDEN = frozenset({"shell", "browse", "fund"})
# Deploy recipe options (cipi app deploy-config) and app limits (cipi app
# limits). The bounds mirror the CLI; a value outside them is refused here
# rather than clamped, because nobody is watching an automatic apply.
KEEP_RELEASES_MIN, KEEP_RELEASES_MAX = 1, 20
# deploy.branch: the same rule as `cipi app edit --branch` (validate_git_branch).
BRANCH_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/-]{0,190}$")
MAX_EXTRA_ARTISAN = 20
MEMORY_LIMIT_RE = re.compile(r"^[0-9]{1,5}[MmGg]?$")
# fpm_max_children: up to what this server's RAM gives a pool (the CLI's cap,
# passed in the environment; 50 without it). request_timeout: seconds.
try:
    FPM_CHILDREN_CAP = max(50, int(os.environ.get("CIPI_FPM_CHILDREN_CAP", "50")))
except ValueError:
    FPM_CHILDREN_CAP = 50
LIMIT_BOUNDS = {"fpm_max_children": (1, FPM_CHILDREN_CAP), "octane_workers": (1, 16), "worker_procs": (1, 20),
                "request_timeout": (10, 86400)}
# Names only, never values: a required .env key is a check, not a secret.
ENV_KEY_RE = re.compile(r"^[A-Z][A-Z0-9_]{0,63}$")
MAX_ENV_REQUIRED = 100
MAX_CRONS = 20


class YamlError(Exception):
    def __init__(self, line, msg):
        super().__init__("line %d: %s" % (line, msg))


# ── Parser ───────────────────────────────────────────────────

def strip_comment(s):
    """Remove a trailing comment, respecting quotes."""
    out = []
    quote = None
    i = 0
    while i < len(s):
        c = s[i]
        if quote:
            out.append(c)
            if c == "\\" and quote == '"' and i + 1 < len(s):
                out.append(s[i + 1])
                i += 2
                continue
            if c == quote:
                quote = None
        else:
            if c in ("'", '"'):
                quote = c
                out.append(c)
            elif c == "#" and (not out or out[-1] in (" ", "\t")):
                break
            else:
                out.append(c)
        i += 1
    return "".join(out).rstrip()


def parse_scalar(raw, lineno):
    s = raw.strip()
    if s == "":
        return None
    first = s[0]
    if first in "&*!":
        raise YamlError(lineno, "anchors, aliases and tags are not supported")
    if first in "|>":
        raise YamlError(lineno, "block scalars are not supported")
    if first == "{":
        raise YamlError(lineno, "flow mappings ({...}) are not supported — use indented keys")
    if first == "[":
        if not s.endswith("]"):
            raise YamlError(lineno, "unterminated flow sequence")
        inner = s[1:-1].strip()
        if inner == "":
            return []
        items = []
        for part in split_flow(inner, lineno):
            items.append(parse_scalar(part, lineno))
        return items
    if first == '"':
        if len(s) < 2 or not s.endswith('"'):
            raise YamlError(lineno, "unterminated double-quoted string")
        body = s[1:-1]
        try:
            return (body.replace("\\\\", "\x00")
                        .replace('\\"', '"')
                        .replace("\\n", "\n")
                        .replace("\\t", "\t")
                        .replace("\x00", "\\"))
        except Exception:
            raise YamlError(lineno, "invalid escape sequence")
    if first == "'":
        if len(s) < 2 or not s.endswith("'"):
            raise YamlError(lineno, "unterminated single-quoted string")
        return s[1:-1].replace("''", "'")

    low = s.lower()
    if low in ("true", "yes", "on"):
        return True
    if low in ("false", "no", "off"):
        return False
    if low in ("null", "~"):
        return None
    if re.match(r"^-?[0-9]+$", s):
        return int(s)
    if re.match(r"^-?[0-9]*\.[0-9]+$", s):
        return float(s)
    if ": " in s or s.endswith(":"):
        raise YamlError(lineno, "unquoted ':' in a value — wrap the value in quotes")
    return s


def split_flow(s, lineno):
    parts, buf, quote = [], [], None
    for c in s:
        if quote:
            buf.append(c)
            if c == quote:
                quote = None
        elif c in ("'", '"'):
            quote = c
            buf.append(c)
        elif c == ",":
            parts.append("".join(buf))
            buf = []
        else:
            buf.append(c)
    if quote:
        raise YamlError(lineno, "unterminated quoted string in flow sequence")
    parts.append("".join(buf))
    return [p.strip() for p in parts if p.strip() != ""]


def split_key(s, lineno):
    """Split 'key: value' at the first structural colon."""
    quote = None
    i = 0
    while i < len(s):
        c = s[i]
        if quote:
            if c == quote:
                quote = None
        elif c in ("'", '"'):
            quote = c
        elif c == ":":
            rest = s[i + 1:]
            if rest == "" or rest[0] in (" ", "\t"):
                return s[:i].strip(), rest.strip()
        i += 1
    raise YamlError(lineno, "expected 'key: value'")


def tokenize(text):
    lines = []
    for n, raw in enumerate(text.split("\n"), start=1):
        raw = raw.replace("\r", "")
        if "\t" in raw[: len(raw) - len(raw.lstrip())]:
            raise YamlError(n, "tabs cannot be used for indentation — use spaces")
        content = strip_comment(raw)
        if content.strip() == "":
            continue
        if content.strip() in ("---", "..."):
            continue
        indent = len(content) - len(content.lstrip(" "))
        stripped = content.strip()
        if stripped.startswith("<<:"):
            raise YamlError(n, "merge keys (<<) are not supported")
        lines.append((indent, stripped, n))
    return lines


def parse_block(lines, idx, indent, depth):
    if depth > MAX_DEPTH:
        raise YamlError(lines[idx][2], "structure nested too deeply (max %d)" % MAX_DEPTH)
    if lines[idx][1].startswith("- "):
        return parse_seq(lines, idx, indent, depth)
    if lines[idx][1] == "-":
        raise YamlError(lines[idx][2], "empty sequence item")
    return parse_map(lines, idx, indent, depth)


def parse_map(lines, idx, indent, depth):
    out = {}
    while idx < len(lines):
        cur_indent, content, lineno = lines[idx]
        if cur_indent < indent:
            break
        if cur_indent > indent:
            raise YamlError(lineno, "unexpected indentation")
        if content.startswith("- "):
            raise YamlError(lineno, "sequence item where a key was expected")
        key, value = split_key(content, lineno)
        if key == "":
            raise YamlError(lineno, "empty key")
        if key in out:
            raise YamlError(lineno, "duplicate key '%s'" % key)
        if value == "":
            if idx + 1 < len(lines) and lines[idx + 1][0] > cur_indent:
                child, idx = parse_block(lines, idx + 1, lines[idx + 1][0], depth + 1)
                out[key] = child
                continue
            out[key] = None
            idx += 1
            continue
        out[key] = parse_scalar(value, lineno)
        idx += 1
    return out, idx


def parse_seq(lines, idx, indent, depth):
    out = []
    while idx < len(lines):
        cur_indent, content, lineno = lines[idx]
        if cur_indent < indent:
            break
        if cur_indent > indent:
            raise YamlError(lineno, "unexpected indentation in sequence")
        if not content.startswith("- "):
            break
        if len(out) >= MAX_SEQ:
            raise YamlError(lineno, "too many list items (max %d)" % MAX_SEQ)
        item = content[2:].strip()
        try:
            key, value = split_key(item, lineno)
            is_map = True
        except YamlError:
            is_map = False
        if is_map:
            # A mapping opened on the dash line: re-read it as a block whose
            # indent starts just past "- ".
            sub_indent = cur_indent + 2
            sub = [(sub_indent, item, lineno)]
            j = idx + 1
            while j < len(lines) and lines[j][0] >= sub_indent and not (
                lines[j][0] == cur_indent and lines[j][1].startswith("- ")
            ):
                if lines[j][0] < sub_indent:
                    break
                sub.append(lines[j])
                j += 1
            value_map, consumed = parse_map(sub, 0, sub_indent, depth + 1)
            if consumed != len(sub):
                raise YamlError(sub[consumed][2], "unexpected indentation in list item")
            out.append(value_map)
            idx = j
        else:
            out.append(parse_scalar(item, lineno))
            idx += 1
    return out, idx


def parse(text):
    lines = tokenize(text)
    if not lines:
        return {}
    if lines[0][0] != 0:
        raise YamlError(lines[0][2], "file must start at column 0")
    value, idx = parse_block(lines, 0, 0, 1)
    if idx != len(lines):
        raise YamlError(lines[idx][2], "unexpected content")
    return value


# ── Validation ───────────────────────────────────────────────

class Validator:
    def __init__(self, app):
        self.app = app
        self.errors = []
        self.warnings = []

    def err(self, path, msg):
        self.errors.append("%s: %s" % (path, msg))

    def warn(self, path, msg):
        self.warnings.append("%s: %s" % (path, msg))

    def expect_map(self, value, path):
        if value is None:
            return {}
        if not isinstance(value, dict):
            self.err(path, "expected a mapping of keys")
            return None
        return value

    def expect_list(self, value, path):
        if value is None:
            return []
        if not isinstance(value, list):
            self.err(path, "expected a list")
            return None
        return value

    def unknown_keys(self, value, allowed, path):
        for k in value:
            if k not in allowed:
                self.err("%s.%s" % (path, k),
                         "unknown key (allowed: %s)" % ", ".join(sorted(allowed)))

    def as_str(self, value, path):
        if isinstance(value, bool) or value is None:
            self.err(path, "expected a string")
            return None
        if isinstance(value, (int, float)):
            return str(value)
        if not isinstance(value, str):
            self.err(path, "expected a string")
            return None
        return value

    def as_int(self, value, path, lo, hi):
        if isinstance(value, bool) or not isinstance(value, int):
            self.err(path, "expected a whole number")
            return None
        if value < lo or value > hi:
            self.err(path, "must be between %d and %d" % (lo, hi))
            return None
        return value

    def as_bool(self, value, path):
        if not isinstance(value, bool):
            self.err(path, "expected true or false")
            return None
        return value

    # ── sections

    def validate(self, doc):
        if not isinstance(doc, dict):
            self.err("cipi.yml", "the file must be a mapping at the top level")
            return None

        allowed = {"version", "app", "databases", "workers", "backup", "schedule", "health", "deploy",
                   "redirect", "redirects", "proxies", "search", "node", "ssl", "env", "crons", "aws", "serverless"}
        self.unknown_keys(doc, allowed, "cipi.yml")

        version = doc.get("version")
        if version is None:
            self.err("version", "required — add 'version: 1'")
        elif version != 1:
            self.err("version", "unsupported version %r (this Cipi understands version 1)" % (version,))

        out = {}
        if "app" in doc:
            out["app"] = self.v_app(doc["app"])
        if "databases" in doc:
            out["databases"] = self.v_databases(doc["databases"])
        if "workers" in doc:
            out["workers"] = self.v_workers(doc["workers"])
        if "backup" in doc:
            out["backup"] = self.v_backup(doc["backup"])
        if "schedule" in doc:
            b = self.as_bool(doc["schedule"], "schedule")
            if b is not None:
                out["schedule"] = b
        if "search" in doc:
            b = self.as_bool(doc["search"], "search")
            if b is not None:
                out["search"] = b
        if "node" in doc:
            out["node"] = self.v_node(doc["node"])
        if "health" in doc:
            out["health"] = self.v_health(doc["health"])
        if "deploy" in doc:
            out["deploy"] = self.v_deploy(doc["deploy"])
        if "redirect" in doc:
            out["redirect"] = self.v_redirect(doc["redirect"])
        if "redirects" in doc:
            out["redirects"] = self.v_redirects(doc["redirects"])
        if "proxies" in doc:
            out["proxies"] = self.v_proxies(doc["proxies"])
        if "ssl" in doc:
            out["ssl"] = self.v_ssl(doc["ssl"])
        if "env" in doc:
            out["env"] = self.v_env(doc["env"])
        if "crons" in doc:
            out["crons"] = self.v_crons(doc["crons"])
        if "aws" in doc:
            out["aws"] = self.v_aws(doc["aws"])
        if "serverless" in doc:
            sl = self.v_serverless(doc["serverless"])
            if sl is not None:
                out["serverless"] = sl
        return out

    # ── serverless (lib/serverless.sh): the app on AWS Lambda with Bref.
    # false turns it off; previews and queues are names kept for later:
    # refused, never skipped.

    def v_serverless(self, node):
        if isinstance(node, bool):
            if node:
                self.err("serverless", "true is not enough — give mode: offload or primary (false turns Lambda off)")
                return None
            return {"disabled": True}
        m = self.expect_map(node, "serverless")
        if m is None:
            return None
        self.unknown_keys(m, {"mode", "runtime", "web", "offload", "primary", "previews", "queues"}, "serverless")
        for k in ("previews", "queues"):
            if k in m:
                self.err("serverless." + k, "not available yet — this Cipi runs the web requests of a Laravel app on Lambda (offload or primary)")
        mode = self.as_str(m.get("mode"), "serverless.mode") if "mode" in m else None
        if mode not in ("offload", "primary"):
            self.err("serverless.mode", "offload (some routes on Lambda) or primary (the whole app behind CloudFront)")
            return None
        out = {"mode": mode}
        if "runtime" in m:
            rt = self.as_str(m["runtime"], "serverless.runtime")
            if rt is not None and rt != "bref":
                self.err("serverless.runtime", "bref is the runtime this Cipi deploys")
        if "web" in m:
            w = self.expect_map(m["web"], "serverless.web")
            if w is not None:
                self.unknown_keys(w, {"memory", "timeout", "concurrency"}, "serverless.web")
                web = {}
                if "memory" in w:
                    v = self.as_int(w["memory"], "serverless.web.memory", 128, 10240)
                    if v is not None:
                        web["memory"] = v
                if "timeout" in w:
                    hi = 28 if mode == "primary" else 900
                    v = self.as_int(w["timeout"], "serverless.web.timeout", 1, hi)
                    if v is not None:
                        web["timeout"] = v
                if "concurrency" in w:
                    v = self.as_int(w["concurrency"], "serverless.web.concurrency", 1, 1000)
                    if v is not None:
                        web["concurrency"] = v
                out["web"] = web
        # The characters lib/routes.sh accepts in a path nginx matches.
        prefix_re = re.compile(r"^/[A-Za-z0-9._~+@:,=/-]*/$")
        def prefixes(node, path, lo, hi):
            lst = self.expect_list(node, path)
            if lst is None:
                return []
            if len(lst) < lo or len(lst) > hi:
                self.err(path, "between %d and %d prefixes" % (lo, hi))
            res = []
            for i, p in enumerate(lst):
                ps = self.as_str(p, "%s[%d]" % (path, i))
                if ps is None:
                    continue
                if ps == "/" or not prefix_re.match(ps) or ".." in ps or "//" in ps or "%" in ps:
                    self.err("%s[%d]" % (path, i), "invalid prefix %r — like /pdf/, with both slashes, not /" % ps)
                elif ps.startswith("/.well-known/"):
                    self.err("%s[%d]" % (path, i), "%s is Let's Encrypt's" % ps)
                elif ps not in res:
                    res.append(ps)
            return res
        if "offload" in m:
            if mode != "offload":
                self.err("serverless.offload", "only with mode: offload")
            else:
                o = self.expect_map(m["offload"], "serverless.offload")
                if o is not None:
                    self.unknown_keys(o, {"routes"}, "serverless.offload")
                    if "routes" not in o:
                        self.err("serverless.offload", "'routes' is required: the prefixes Lambda serves")
                    else:
                        out["offload"] = {"routes": prefixes(o["routes"], "serverless.offload.routes", 1, 10)}
        elif mode == "offload":
            self.err("serverless.offload", "mode: offload needs offload.routes — the prefixes Lambda serves")
        if "primary" in m:
            if mode != "primary":
                self.err("serverless.primary", "only with mode: primary")
            else:
                pm = self.expect_map(m["primary"], "serverless.primary")
                if pm is not None:
                    self.unknown_keys(pm, {"assets", "routes_vps", "origin"}, "serverless.primary")
                    po = {}
                    if "assets" in pm:
                        lst = self.expect_list(pm["assets"], "serverless.primary.assets")
                        if lst is not None:
                            if len(lst) > 20:
                                self.err("serverless.primary.assets", "at most 20")
                            assets = []
                            for i, a in enumerate(lst):
                                av = self.as_str(a, "serverless.primary.assets[%d]" % i)
                                if av is None:
                                    continue
                                if not re.match(r"^[A-Za-z0-9][A-Za-z0-9._-]*(/[A-Za-z0-9][A-Za-z0-9._-]*)*$", av) or ".." in av:
                                    self.err("serverless.primary.assets[%d]" % i, "a file or folder of public/, like build or favicon.ico")
                                elif av not in assets:
                                    assets.append(av)
                            po["assets"] = assets
                    if "routes_vps" in pm:
                        po["routes_vps"] = prefixes(pm["routes_vps"], "serverless.primary.routes_vps", 0, 4)
                    if "origin" in pm:
                        ov = self.as_str(pm["origin"], "serverless.primary.origin")
                        if ov is not None:
                            ov = ov.lower()
                            if len(ov) > 253 or not AWS_DOMAIN_RE.match(ov):
                                self.err("serverless.primary.origin", "a hostname of this server, like origin.example.com")
                            else:
                                po["origin"] = ov
                    out["primary"] = po
        return out

    # ── aws (lib/aws.sh, lib/aws-data.sh): SES, S3, RDS, ElastiCache and SQS
    # for the app.

    def v_aws_instance(self, node, path, class_re, default_class, extra):
        """true, or {dedicated, class[, sessions]}: an RDS or ElastiCache
        instance — the server's shared one, or one of the app's own."""
        if isinstance(node, bool):
            if not node:
                return None
            out = {"dedicated": False, "class": default_class}
            for k in extra:
                out[k] = False
            return out
        mm = self.expect_map(node, path)
        if mm is None:
            return None
        self.unknown_keys(mm, {"dedicated", "class"} | set(extra), path)
        out = {"dedicated": False, "class": default_class}
        if "dedicated" in mm:
            b = self.as_bool(mm["dedicated"], path + ".dedicated")
            if b is not None:
                out["dedicated"] = b
        if "class" in mm:
            c = self.as_str(mm["class"], path + ".class")
            if c is not None:
                if len(c) > 40 or not class_re.match(c):
                    self.err(path + ".class", "invalid class %r — like %s" % (c, default_class))
                else:
                    out["class"] = c
        for k in extra:
            out[k] = False
            if k in mm:
                b = self.as_bool(mm[k], "%s.%s" % (path, k))
                if b is not None:
                    out[k] = b
        return out

    def v_aws(self, node):
        m = self.expect_map(node, "aws")
        if m is None:
            return None
        self.unknown_keys(m, {"mail", "storage", "database", "cache", "queues"}, "aws")
        out = {}
        if "database" in m:
            d = self.v_aws_instance(m["database"], "aws.database", AWS_DB_CLASS_RE, "db.t4g.micro", [])
            if d is not None:
                out["database"] = d
        if "cache" in m:
            c = self.v_aws_instance(m["cache"], "aws.cache", AWS_CACHE_CLASS_RE, "cache.t4g.micro", ["sessions"])
            if c is not None:
                out["cache"] = c
        if "queues" in m:
            lst = self.expect_list(m["queues"], "aws.queues")
            if lst is not None:
                names = []
                for i, q in enumerate(lst):
                    path = "aws.queues[%d]" % i
                    qs = self.as_str(q, path)
                    if qs is None:
                        continue
                    if not AWS_QUEUE_RE.match(qs):
                        self.err(path, "invalid queue %r — lowercase letters, digits, - and _ (36 at most)" % qs)
                    elif qs not in names:
                        names.append(qs)
                if len(names) > 10:
                    self.err("aws.queues", "at most 10 queues")
                elif names:
                    out["queues"] = names
        if "mail" in m:
            mm = self.expect_map(m["mail"], "aws.mail")
            if mm is not None:
                self.unknown_keys(mm, {"domain"}, "aws.mail")
                if "domain" not in mm:
                    self.err("aws.mail", "'domain' is required")
                else:
                    d = self.as_str(mm.get("domain"), "aws.mail.domain")
                    if d is not None:
                        d = d.lower()
                        if len(d) > 253 or not AWS_DOMAIN_RE.match(d):
                            self.err("aws.mail.domain", "invalid domain %r" % d)
                        else:
                            out["mail"] = {"domain": d}
        if "storage" in m:
            s = m["storage"]
            if isinstance(s, bool):
                if s:
                    out["storage"] = {"public": []}
            else:
                sm = self.expect_map(s, "aws.storage")
                if sm is not None:
                    self.unknown_keys(sm, {"public"}, "aws.storage")
                    pub = []
                    if "public" in sm:
                        lst = self.expect_list(sm["public"], "aws.storage.public")
                        if lst is not None:
                            if len(lst) > 10:
                                self.err("aws.storage.public", "at most 10 prefixes")
                            for i, p in enumerate(lst):
                                path = "aws.storage.public[%d]" % i
                                ps = self.as_str(p, path)
                                if ps is None:
                                    continue
                                if not AWS_PREFIX_RE.match(ps) or ".." in ps or "//" in ps:
                                    self.err(path, "invalid prefix %r — relative, ending with / (avatars/)" % ps)
                                elif ps not in pub:
                                    pub.append(ps)
                    out["storage"] = {"public": pub}
        return out

    # ── ssl (cipi ssl force)

    def v_ssl(self, node):
        m = self.expect_map(node, "ssl")
        if m is None:
            return {}
        self.unknown_keys(m, {"force_https"}, "ssl")
        out = {}
        if "force_https" in m:
            b = self.as_bool(m["force_https"], "ssl.force_https")
            if b is not None:
                out["force_https"] = b
        return out

    # ── env.required — names the .env must carry, never their values

    def v_env(self, node):
        m = self.expect_map(node, "env")
        if m is None:
            return {}
        self.unknown_keys(m, {"required"}, "env")
        out = {}
        if "required" in m:
            lst = self.expect_list(m["required"], "env.required")
            if lst is None:
                return out
            if len(lst) > MAX_ENV_REQUIRED:
                self.err("env.required", "at most %d variables" % MAX_ENV_REQUIRED)
                return out
            keys, seen = [], set()
            for i, item in enumerate(lst):
                p = "env.required[%d]" % i
                s = self.as_str(item, p)
                if s is None:
                    continue
                if not ENV_KEY_RE.match(s):
                    self.err(p, "invalid variable name %r (UPPER_CASE letters, digits and _)" % s)
                    continue
                if s in seen:
                    self.err(p, "duplicate variable %r" % s)
                    continue
                seen.add(s)
                keys.append(s)
            out["required"] = keys
        return out

    # ── crons — scheduled commands through the deploy.post runners

    def v_cron_schedule(self, m, path):
        """Returns ('every'|'cron', value) or None. Same rules as backup profiles."""
        if "every" in m and "cron" in m:
            self.err(path, "use either 'every' or 'cron', not both")
            return None
        if "every" in m:
            s = self.as_str(m["every"], path + ".every")
            if s is None:
                return None
            mm = EVERY_RE.match(s)
            if not mm:
                self.err(path + ".every", "expected a value like 30m, 6h or 1d")
                return None
            num, unit = int(mm.group(1)), mm.group(2)
            if num == 0:
                self.err(path + ".every", "must be greater than zero")
                return None
            if unit == "m" and (num > 59 or 60 % num != 0):
                self.err(path + ".every", "minutes must divide 60 evenly (5m, 10m, 15m, 20m, 30m)")
                return None
            if unit == "h" and (num > 23 or 24 % num != 0):
                self.err(path + ".every", "hours must divide 24 evenly (1h, 2h, 3h, 4h, 6h, 8h, 12h)")
                return None
            if unit == "d" and num > 28:
                self.err(path + ".every", "at most 28 days")
                return None
            return ("every", s)
        if "cron" in m:
            s = self.as_str(m["cron"], path + ".cron")
            if s is None:
                return None
            if not CRON_RE.fullmatch(s) or len(s.split()) != 5:
                self.err(path + ".cron", "expected five cron fields using digits and * / , - only")
                return None
            # One space between fields: the crontab line is compared with what
            # is installed, so the same schedule must always read the same.
            return ("cron", " ".join(s.split()))
        self.err(path, "'every' (30m, 6h, 1d) or 'cron' is required")
        return None

    def v_crons(self, node):
        lst = self.expect_list(node, "crons")
        if lst is None:
            return []
        if len(lst) > MAX_CRONS:
            self.err("crons", "at most %d scheduled commands" % MAX_CRONS)
            return []
        out = []
        for i, item in enumerate(lst):
            p = "crons[%d]" % i
            m = self.expect_map(item, p)
            if m is None:
                continue
            self.unknown_keys(m, {"every", "cron", "run"}, p)
            sched = self.v_cron_schedule(m, p)
            if sched is None:
                continue
            run = m.get("run")
            if not isinstance(run, str) or not run.strip():
                self.err(p + ".run", "a command string using the deploy.post runners "
                                     "(artisan, npm, composer, php, node, …) is required")
                continue
            step = self.v_deploy_post_string(run.strip(), p + ".run")
            if step is None:
                continue
            entry = {sched[0]: sched[1]}
            entry.update(step)
            out.append(entry)
        return out

    # ── Node frontend apps (lib/node.sh)

    def v_node(self, node):
        m = self.expect_map(node, "node")
        if m is None:
            return {}
        self.unknown_keys(m, {"framework", "mode", "version", "build", "start", "output", "health_path", "shared_dirs"}, "node")
        out = {}
        if "framework" in m:
            fw = self.as_str(m["framework"], "node.framework")
            if fw is not None:
                if fw not in NODE_FRAMEWORKS:
                    self.err("node.framework", "must be one of %s" % ", ".join(sorted(NODE_FRAMEWORKS)))
                else:
                    out["framework"] = fw
        if "mode" in m:
            mode = self.as_str(m["mode"], "node.mode")
            if mode is not None:
                if mode not in NODE_MODES:
                    self.err("node.mode", "must be spa, static or ssr")
                else:
                    out["mode"] = mode
        if "version" in m:
            v = m["version"]
            if isinstance(v, bool) or not isinstance(v, (int, str)) or not re.match(r"^[2-9][0-9]$", str(v)) or int(v) % 2:
                self.err("node.version", "must be an even (LTS) major such as 22 or 24")
            else:
                out["version"] = str(v)
        if "build" in m:
            b = self.as_str(m["build"], "node.build")
            if b is not None:
                bad = (len(b) > 200 or any(c in b for c in "|<>`") or "$(" in b
                       or not NODE_BUILD_RE.match(b) or b.split(" ")[0] not in NODE_RUNNERS)
                if bad:
                    self.err("node.build", "a command starting with node/npm/npx/pnpm/yarn/bun, no pipes, redirects or substitutions")
                else:
                    out["build"] = b
        if "start" in m:
            st = self.as_str(m["start"], "node.start")
            if st is not None:
                words = st.split()
                if (not 2 <= len(words) <= 12 or words[0] not in NODE_RUNNERS or ".." in st
                        or not all(NODE_ARG_RE.match(w) for w in words)):
                    self.err("node.start", "a Node runner (node npm npx pnpm yarn bun) and plain arguments — it runs without a shell")
                else:
                    out["start"] = st
        if "output" in m:
            o = self.as_str(m["output"], "node.output")
            if o is not None:
                o = o.rstrip("/")
                segs = o.split("/")
                if (not NODE_OUTPUT_RE.match(o) or ".." in o or "//" in o or o == "."
                        or any(sg in (".git", ".ssh", "node_modules") or sg.startswith((".git", ".env")) for sg in segs)):
                    self.err("node.output", "a directory inside the repository, e.g. dist — never the root, .git, .env or node_modules")
                else:
                    out["output"] = o
        if "health_path" in m:
            h = self.as_str(m["health_path"], "node.health_path")
            if h is not None:
                if not NODE_HEALTH_RE.match(h):
                    self.err("node.health_path", "must be a path such as / or /api/health")
                else:
                    out["health_path"] = h
        if "shared_dirs" in m:
            lst = self.expect_list(m["shared_dirs"], "node.shared_dirs")
            if lst is not None:
                # One string, as apps.json has it. What overlaps what is
                # checked with the app's output (_node_shared_dirs_clean).
                dirs = []
                for i, d in enumerate(lst):
                    p = "node.shared_dirs[%d]" % i
                    d = self.as_str(d, p)
                    if d is None:
                        continue
                    d = d.rstrip("/")
                    segs = d.split("/")
                    if (not NODE_OUTPUT_RE.match(d) or ".." in d or "//" in d or "." in segs
                            or d in (".next", ".nuxt", ".output")
                            or any(sg in (".ssh", "node_modules") or sg.startswith((".git", ".env")) for sg in segs)):
                        self.err(p, "a directory inside the repository that the app writes to, e.g. media")
                    else:
                        dirs.append(d)
                if len(lst) > 10:
                    self.err("node.shared_dirs", "at most 10 directories")
                out["shared_dirs"] = ",".join(dirs)
        return out

    # ── nginx routes (lib/routes.sh)

    def v_code(self, m, path):
        if "code" not in m:
            return 301
        v = m["code"]
        if isinstance(v, bool) or not isinstance(v, int) or v not in REDIRECT_CODES:
            self.err(path + ".code", "must be 301, 302, 307 or 308")
            return None
        return v

    def v_redirect(self, node):
        m = self.expect_map(node, "redirect")
        if m is None:
            return {}
        self.unknown_keys(m, {"enabled", "to", "code", "keep_path"}, "redirect")
        enabled = True
        if "enabled" in m:
            b = self.as_bool(m["enabled"], "redirect.enabled")
            if b is None:
                return {}
            enabled = b
        if "to" not in m:
            if enabled:
                self.err("redirect", "'to' is required (or use 'enabled: false' to remove the app redirect)")
                return {}
            for k in m:
                if k != "enabled":
                    self.err("redirect." + k, "cannot be set without 'to'")
            return {"enabled": False}
        to = self.as_str(m["to"], "redirect.to")
        if to is None:
            return {}
        if not ROUTE_URL_RE.match(to):
            self.err("redirect.to", "must be an http:// or https:// URL")
            return {}
        code = self.v_code(m, "redirect")
        keep = True
        if "keep_path" in m:
            keep = self.as_bool(m["keep_path"], "redirect.keep_path")
        if code is None or keep is None:
            return {}
        return {"enabled": enabled, "to": to, "code": code, "keep_path": keep}

    def v_redirects(self, node):
        lst = self.expect_list(node, "redirects")
        if lst is None:
            return []
        if len(lst) > MAX_REDIRECTS:
            self.err("redirects", "at most %d path redirects" % MAX_REDIRECTS)
            return []
        out, seen = [], set()
        for i, item in enumerate(lst):
            p = "redirects[%d]" % i
            m = self.expect_map(item, p)
            if m is None:
                continue
            self.unknown_keys(m, {"from", "to", "code", "keep_path"}, p)
            src = self.as_str(m.get("from"), p + ".from")
            dst = self.as_str(m.get("to"), p + ".to")
            if src is None or dst is None:
                self.err(p, "'from' and 'to' are required")
                continue
            if not src.startswith("/"):
                src = "/" + src
            if not ROUTE_PATH_RE.match(src) or "//" in src or ".." in src:
                self.err(p + ".from", "invalid path %r (letters, digits and . _ ~ / + @ : , = - only, "
                                    "written decoded without %%-escapes)" % src)
                continue
            if dst.startswith("/"):
                if not ROUTE_TARGET_PATH_RE.match(dst) or ".." in dst:
                    self.err(p + ".to", "invalid target path %r" % dst)
                    continue
            elif not ROUTE_URL_RE.match(dst):
                self.err(p + ".to", "must be a /path or an http(s):// URL")
                continue
            if src in seen:
                self.err(p + ".from", "duplicate redirect from %r" % src)
                continue
            seen.add(src)
            code = self.v_code(m, p)
            keep = True
            if "keep_path" in m:
                keep = self.as_bool(m["keep_path"], p + ".keep_path")
            if code is None or keep is None:
                continue
            out.append({"from": src, "to": dst, "code": code, "keep_path": keep})
        return out

    def v_proxies(self, node):
        lst = self.expect_list(node, "proxies")
        if lst is None:
            return []
        if len(lst) > MAX_PROXIES:
            self.err("proxies", "at most %d proxies" % MAX_PROXIES)
            return []
        out, seen = [], set()
        for i, item in enumerate(lst):
            p = "proxies[%d]" % i
            m = self.expect_map(item, p)
            if m is None:
                continue
            self.unknown_keys(m, {"prefix", "upstream", "strip_prefix", "preserve_host",
                                  "timeout", "buffering"}, p)
            prefix = self.as_str(m.get("prefix"), p + ".prefix")
            upstream = self.as_str(m.get("upstream"), p + ".upstream")
            if prefix is None or upstream is None:
                self.err(p, "'prefix' and 'upstream' are required")
                continue
            if not prefix.startswith("/"):
                prefix = "/" + prefix
            if not prefix.endswith("/"):
                prefix = prefix + "/"
            if not ROUTE_PATH_RE.match(prefix) or "//" in prefix or ".." in prefix:
                self.err(p + ".prefix", "invalid prefix %r" % prefix)
                continue
            if not ROUTE_UPSTREAM_RE.match(upstream):
                self.err(p + ".upstream", "must be http(s)://host[:port][/path] with no query or fragment")
                continue
            if prefix in seen:
                self.err(p + ".prefix", "duplicate proxy prefix %r" % prefix)
                continue
            seen.add(prefix)
            entry = {"prefix": prefix, "upstream": upstream, "strip_prefix": False,
                     "preserve_host": False, "timeout": 60, "buffering": True}
            ok = True
            for field in ("strip_prefix", "preserve_host", "buffering"):
                if field in m:
                    b = self.as_bool(m[field], "%s.%s" % (p, field))
                    if b is None:
                        ok = False
                    else:
                        entry[field] = b
            if "timeout" in m:
                t = self.as_int(m["timeout"], p + ".timeout", 1, 3600)
                if t is None:
                    ok = False
                else:
                    entry["timeout"] = t
            if ok:
                out.append(entry)
        return out

    def v_deploy(self, node):
        m = self.expect_map(node, "deploy")
        if m is None:
            return {}
        self.unknown_keys(m, {"post", "post_on_failure", "keep_releases", "migrate",
                              "optimize", "storage_link", "queue_restart",
                              "horizon_terminate", "extra_artisan", "predeploy_snapshot",
                              "build_timeout", "step_timeout", "shared_dirs",
                              "snapshot", "node_build", "branch"}, "deploy")
        out = {"post_on_failure": "warn", "post": []}

        # The git branch this app deploys (cipi app edit --branch). Applied
        # after the deploy that carries it, so it takes effect from the next
        # one: the usual pattern is cipi-staging.yml with branch develop and
        # cipi.yml with branch main. Same characters as the CLI accepts, and
        # never '..', which git itself refuses.
        if "branch" in m:
            b = self.as_str(m["branch"], "deploy.branch")
            if b is not None:
                if not BRANCH_RE.match(b) or ".." in b:
                    self.err("deploy.branch", "a git branch name: letters, digits, '.', '_', '/' and '-' (max 191 chars), never '..'")
                else:
                    out["branch"] = b

        if "post_on_failure" in m:
            s = self.as_str(m["post_on_failure"], "deploy.post_on_failure")
            if s is not None:
                if s not in ("warn", "abort"):
                    self.err("deploy.post_on_failure", "must be 'warn' or 'abort'")
                else:
                    out["post_on_failure"] = s

        # Recipe options, with the names `cipi app deploy-config` prints and
        # takes as flags. Only declared keys are reconciled.
        if "keep_releases" in m:
            v = self.as_int(m["keep_releases"], "deploy.keep_releases",
                            KEEP_RELEASES_MIN, KEEP_RELEASES_MAX)
            if v is not None:
                out["keep_releases"] = v
        # The two clocks of a deploy, in seconds (deploy_timeout_bounds in
        # common.sh): the frontend build, and every other command.
        for field, lo, hi in (("build_timeout", 60, 3600), ("step_timeout", 60, 1800)):
            if field in m:
                v = self.as_int(m[field], "deploy." + field, lo, hi)
                if v is not None:
                    out[field] = v
        for field in ("migrate", "optimize", "storage_link", "queue_restart",
                      "horizon_terminate"):
            if field in m:
                b = self.as_bool(m[field], "deploy." + field)
                if b is not None:
                    out[field] = b
        # 'snapshot' is the spelling of 5.1–5.5.1, still read; the data always
        # carries predeploy_snapshot.
        if "snapshot" in m and "predeploy_snapshot" in m:
            self.err("deploy.snapshot", "use 'predeploy_snapshot' (its older name 'snapshot' is still read), not both")
        else:
            key = "predeploy_snapshot" if "predeploy_snapshot" in m else "snapshot"
            if key in m:
                b = self.as_bool(m[key], "deploy." + key)
                if b is not None:
                    out["predeploy_snapshot"] = b
        # What the app writes beyond what its type shares (cipi app edit
        # --shared-dirs): one string, as apps.json has it. What overlaps what
        # is checked against the app's type at plan time (shared_dirs_clean).
        if "shared_dirs" in m:
            sd = m["shared_dirs"]
            if sd is False or sd == "" or sd == []:
                out["shared_dirs"] = ""
            else:
                lst = self.expect_list(sd, "deploy.shared_dirs")
                if lst is not None:
                    dirs = []
                    for i, d in enumerate(lst):
                        p = "deploy.shared_dirs[%d]" % i
                        d = self.as_str(d, p)
                        if d is None:
                            continue
                        d = d.strip().rstrip("/")
                        if d.startswith("./"):
                            d = d[2:]
                        segs = d.split("/")
                        if (not NODE_OUTPUT_RE.match(d) or ".." in d or "//" in d or "." in segs or d.startswith(".")
                                or any(sg in (".ssh", "node_modules", "vendor") or sg.startswith((".git", ".env")) for sg in segs)):
                            self.err(p, "a directory inside the repository that the app writes to, e.g. public/uploads")
                        else:
                            dirs.append(d)
                    if len(lst) > 10:
                        self.err("deploy.shared_dirs", "at most 10 directories")
                    out["shared_dirs"] = ",".join(dirs)
        # The asset build of a Laravel app (cipi app deploy-config --node-build):
        # it runs inside the recipe, after composer install and before the
        # release goes live. false or "" removes it.
        if "node_build" in m:
            nb = m["node_build"]
            if nb is False or nb == "":
                out["node_build"] = ""
            else:
                b = self.as_str(nb, "deploy.node_build")
                if b is not None:
                    bad = (len(b) > 200 or any(c in b for c in "|<>`") or "$(" in b
                           or not NODE_BUILD_RE.match(b) or b.split(" ")[0] not in NODE_RUNNERS)
                    if bad:
                        self.err("deploy.node_build", "a command starting with node/npm/npx/pnpm/yarn/bun, no pipes, redirects or substitutions (or false for none)")
                    else:
                        out["node_build"] = b
        if "extra_artisan" in m:
            lst = self.expect_list(m["extra_artisan"], "deploy.extra_artisan")
            if lst is not None:
                if len(lst) > MAX_EXTRA_ARTISAN:
                    self.err("deploy.extra_artisan", "at most %d commands" % MAX_EXTRA_ARTISAN)
                else:
                    cmds, seen = [], set()
                    ok = True
                    for i, item in enumerate(lst):
                        p = "deploy.extra_artisan[%d]" % i
                        s = self.as_str(item, p)
                        if s is None:
                            ok = False
                            continue
                        if not ARTISAN_CMD_RE.match(s) or s.lower() == "tinker":
                            self.err(p, "invalid artisan command %r (tinker is never allowed)" % s)
                            ok = False
                            continue
                        if s in seen:
                            self.err(p, "duplicate command %r" % s)
                            ok = False
                            continue
                        seen.add(s)
                        cmds.append(s)
                    if ok:
                        out["extra_artisan"] = cmds

        if "post" not in m:
            return out
        lst = self.expect_list(m["post"], "deploy.post")
        if lst is None:
            return out
        if len(lst) > MAX_POST_STEPS:
            self.err("deploy.post", "at most %d steps" % MAX_POST_STEPS)
            return out
        for i, item in enumerate(lst):
            step = self.v_deploy_post_step(item, "deploy.post[%d]" % i)
            if step is not None:
                out["post"].append(step)
        return out

    def valid_post_arg(self, arg, path):
        if not isinstance(arg, str):
            self.err(path, "expected a string")
            return False
        if not POST_ARG_RE.match(arg):
            self.err(path, "contains disallowed characters — use letters, digits, -_.:/@=+ only")
            return False
        if ".." in arg:
            self.err(path, "path traversal (..) is not allowed")
            return False
        return True

    def v_deploy_post_step(self, item, path):
        if isinstance(item, str):
            return self.v_deploy_post_string(item.strip(), path)
        if isinstance(item, dict):
            if "run" in item:
                return self.v_deploy_post_structured(item, path)
            if len(item) == 1:
                runner = next(iter(item))
                if runner in POST_RUNNERS:
                    val = item[runner]
                    if isinstance(val, str):
                        return self.v_deploy_post_string("%s %s" % (runner, val.strip()), path)
                    if isinstance(val, list):
                        parts = [runner]
                        for j, a in enumerate(val):
                            if not self.valid_post_arg(str(a), "%s[%d]" % (path, j)):
                                return None
                            parts.append(str(a))
                        return self.v_deploy_post_string(" ".join(parts), path)
            self.err(path, "expected a string, a one-key map (artisan: …), or an object with 'run:'")
            return None
        self.err(path, "expected a string or a mapping")
        return None

    def v_deploy_post_string(self, s, path):
        if not s:
            self.err(path, "empty step")
            return None
        parts = s.split()
        if not parts:
            self.err(path, "empty step")
            return None
        runner = parts[0]
        if runner not in POST_RUNNERS:
            self.err(path, "unknown runner %r — allowed: %s" % (
                runner, ", ".join(sorted(POST_RUNNERS))))
            return None
        argv = parts[1:]
        return self.v_deploy_post_argv(runner, argv, path)

    def v_deploy_post_structured(self, item, path):
        runner = self.as_str(item.get("run"), path + ".run")
        if runner is None:
            return None
        if runner not in POST_RUNNERS:
            self.err(path + ".run", "unknown runner %r — allowed: %s" % (
                runner, ", ".join(sorted(POST_RUNNERS))))
            return None
        argv = []
        if runner == "artisan":
            cmd = self.as_str(item.get("command"), path + ".command")
            if cmd is None:
                self.err(path, "'command' is required when run is artisan")
                return None
            if not ARTISAN_CMD_RE.match(cmd):
                self.err(path + ".command", "invalid artisan command name")
                return None
            if cmd.lower() == "tinker":
                self.err(path + ".command", "artisan tinker is not allowed")
                return None
            argv.append(cmd)
        if "args" in item:
            alst = self.expect_list(item["args"], path + ".args")
            if alst is None:
                return None
            if len(alst) > MAX_POST_ARGS:
                self.err(path + ".args", "at most %d arguments" % MAX_POST_ARGS)
                return None
            for j, a in enumerate(alst):
                if not self.valid_post_arg(str(a), path + ".args[%d]" % j):
                    return None
                argv.append(str(a))
        elif runner != "artisan":
            self.err(path, "'args' is required when run is not artisan")
            return None
        if item.get("force") is True and runner == "artisan":
            if "--force" not in argv:
                argv.append("--force")
        for k in item:
            if k not in ("run", "command", "args", "force"):
                self.err(path + "." + k, "unknown key")
        return self.v_deploy_post_argv(runner, argv, path)

    def v_deploy_post_argv(self, runner, argv, path):
        if len(argv) > MAX_POST_ARGS:
            self.err(path, "at most %d arguments" % MAX_POST_ARGS)
            return None
        if runner == "artisan":
            if not argv:
                self.err(path, "artisan requires a command (e.g. 'artisan cache:clear')")
                return None
            if not ARTISAN_CMD_RE.match(argv[0]):
                self.err(path, "invalid artisan command %r" % argv[0])
                return None
            if argv[0].lower() == "tinker":
                self.err(path, "artisan tinker is not allowed")
                return None
            for j, a in enumerate(argv[1:], 1):
                if not self.valid_post_arg(a, path + "[%d]" % j):
                    return None
        elif runner in ("npm", "npx", "yarn", "pnpm"):
            if not argv:
                self.err(path, "%s requires at least one argument (e.g. 'npm run build')" % runner)
                return None
            if argv[0] in NPM_FORBIDDEN:
                self.err(path, "%s %s is not allowed" % (runner, argv[0]))
                return None
            for j, a in enumerate(argv):
                if not self.valid_post_arg(a, path + "[%d]" % j):
                    return None
        elif runner == "composer":
            if not argv:
                self.err(path, "composer requires at least one argument")
                return None
            if argv[0] in COMPOSER_FORBIDDEN:
                self.err(path, "composer %s is not allowed" % argv[0])
                return None
            for j, a in enumerate(argv):
                if not self.valid_post_arg(a, path + "[%d]" % j):
                    return None
        elif runner in ("php", "node"):
            if len(argv) != 1:
                self.err(path, "%s requires exactly one script path" % runner)
                return None
            if not REL_SCRIPT_RE.match(argv[0]) or argv[0].startswith("/"):
                self.err(path, "script must be a relative path under the release (e.g. scripts/warm.mjs)")
                return None
        return {"run": runner, "argv": argv}

    def v_health(self, node):
        m = self.expect_map(node, "health")
        if m is None:
            return {}
        self.unknown_keys(m, {"enabled", "url", "expect", "grace",
                              "postdeploy", "rollback_on_unhealthy"}, "health")
        out = {}

        if "enabled" in m:
            b = self.as_bool(m["enabled"], "health.enabled")
            if b is None:
                return {}
            out["enabled"] = b
            if b is False:
                # "health: {enabled: false}" removes the healthcheck; nothing
                # else in the section would mean anything.
                for k in m:
                    if k != "enabled":
                        self.err("health." + k, "cannot be combined with 'enabled: false'")
                return out
        else:
            out["enabled"] = True

        if "url" not in m:
            self.err("health", "'url' is required (or use 'enabled: false' to remove the healthcheck)")
            return out
        url = self.as_str(m.get("url"), "health.url")
        if url is None:
            return out
        if not URL_RE.match(url):
            self.err("health.url",
                     "must be a plain http:// or https:// URL with no credentials, "
                     "query string or fragment")
            return out
        # The host is checked against the app's own domains in the plan, where
        # the server state is available: a project file must not be able to
        # point this server's prober at somewhere else on the network.
        out["url"] = url

        if "expect" in m:
            v = self.as_int(m["expect"], "health.expect", 100, 599)
            if v is not None:
                out["expect"] = v
        else:
            out["expect"] = 200

        if "grace" in m:
            v = self.as_int(m["grace"], "health.grace", 0, 120)
            if v is not None:
                out["grace"] = v

        for field in ("postdeploy", "rollback_on_unhealthy"):
            if field in m:
                b = self.as_bool(m[field], "health." + field)
                if b is not None:
                    out[field] = b
        return out

    def v_app(self, node):
        m = self.expect_map(node, "app")
        if m is None:
            return {}
        self.unknown_keys(m, {"php", "aliases", "ini", "www", "basic_auth", "limits"}, "app")
        out = {}

        if "limits" in m:
            lm = self.expect_map(m["limits"], "app.limits")
            if lm is not None:
                limits = {}
                self.unknown_keys(lm, {"memory_limit"} | set(LIMIT_BOUNDS), "app.limits")
                if "memory_limit" in lm:
                    s = lm["memory_limit"]
                    if isinstance(s, int) and not isinstance(s, bool):
                        s = str(s)
                    s = self.as_str(s, "app.limits.memory_limit")
                    if s is not None:
                        if not MEMORY_LIMIT_RE.match(s):
                            self.err("app.limits.memory_limit", "expected a size such as 256M or 1G")
                        else:
                            limits["memory_limit"] = s
                for field, (lo, hi) in sorted(LIMIT_BOUNDS.items()):
                    if field in lm:
                        v = self.as_int(lm[field], "app.limits." + field, lo, hi)
                        if v is not None:
                            limits[field] = v
                out["limits"] = limits

        if "www" in m:
            w = m["www"]
            if w is False or w is None:
                w = "none"
            w = self.as_str(w, "app.www")
            if w is not None:
                if w not in WWW_MODES:
                    self.err("app.www", "must be one of %s" % ", ".join(sorted(WWW_MODES)))
                else:
                    out["www"] = w

        if "basic_auth" in m:
            ba = self.v_basic_auth(m["basic_auth"])
            if ba is not None:
                out["basic_auth"] = ba

        if "php" in m:
            php = self.as_str(m["php"], "app.php")
            if php is not None:
                if php not in PHP_VERSIONS:
                    self.err("app.php", "must be one of %s" % ", ".join(sorted(PHP_VERSIONS)))
                else:
                    out["php"] = php

        if "aliases" in m:
            lst = self.expect_list(m["aliases"], "app.aliases")
            aliases = []
            if lst is not None:
                if len(lst) > 100:
                    self.err("app.aliases", "at most 100 aliases")
                for i, a in enumerate(lst):
                    p = "app.aliases[%d]" % i
                    s = self.as_str(a, p)
                    if s is None:
                        continue
                    if not DOMAIN_RE.match(s):
                        self.err(p, "not a valid hostname: %r" % s)
                        continue
                    if s in aliases:
                        self.err(p, "duplicate alias %r" % s)
                        continue
                    aliases.append(s)
            out["aliases"] = aliases

        if "ini" in m:
            im = self.expect_map(m["ini"], "app.ini")
            ini = {}
            if im is not None:
                for k, v in im.items():
                    p = "app.ini.%s" % k
                    if k not in INI_KEYS:
                        self.err(p, "not a settable PHP setting (see: cipi ini keys)")
                        continue
                    if isinstance(v, bool):
                        ini[k] = "On" if v else "Off"
                        continue
                    s = self.as_str(v, p)
                    if s is None:
                        continue
                    if not re.match(r"^[A-Za-z0-9_.,+/-]{1,64}$", s):
                        self.err(p, "invalid value %r" % s)
                        continue
                    ini[k] = s
            out["ini"] = ini
        return out

    def v_basic_auth(self, node):
        p = "app.basic_auth"
        if isinstance(node, bool):
            if node:
                self.err(p, "list the users that may log in (basic_auth.users)")
                return None
            return {"enabled": False}
        m = self.expect_map(node, p)
        if m is None:
            return None
        self.unknown_keys(m, {"enabled", "users"}, p)
        enabled = True
        if "enabled" in m:
            enabled = self.as_bool(m["enabled"], p + ".enabled")
            if enabled is None:
                return None
        if not enabled:
            for k in m:
                if k != "enabled":
                    self.err(p + "." + k, "cannot be combined with 'enabled: false'")
            return {"enabled": False}
        lst = self.expect_list(m.get("users"), p + ".users")
        if lst is None:
            return None
        if not lst:
            self.err(p + ".users", "at least one user is required")
            return None
        if len(lst) > MAX_BASICAUTH_USERS:
            self.err(p + ".users", "at most %d users" % MAX_BASICAUTH_USERS)
            return None
        users, seen = [], set()
        for i, item in enumerate(lst):
            ip = "%s.users[%d]" % (p, i)
            if isinstance(item, str):
                item = {"name": item}
            um = self.expect_map(item, ip)
            if um is None:
                continue
            self.unknown_keys(um, {"name", "password_hash"}, ip)
            name = self.as_str(um.get("name"), ip + ".name")
            if name is None:
                continue
            if not BASICAUTH_USER_RE.match(name):
                self.err(ip + ".name", "invalid user name %r (letters, digits, . _ -)" % name)
                continue
            if name in seen:
                self.err(ip + ".name", "duplicate user %r" % name)
                continue
            seen.add(name)
            user = {"name": name}
            if "password_hash" in um:
                h = self.as_str(um["password_hash"], ip + ".password_hash")
                if h is None:
                    continue
                bm = BCRYPT_RE.match(h)
                if bm:
                    if int(bm.group(1)) < 10:
                        self.err(ip + ".password_hash", "bcrypt cost must be at least 10")
                        continue
                elif not SHA512CRYPT_RE.match(h):
                    self.err(ip + ".password_hash",
                             "must be a bcrypt ($2y$, cost 10+) or SHA-512 crypt ($6$) hash — "
                             "never a plain password; apr1/MD5 is refused")
                    continue
                user["password_hash"] = h
            users.append(user)
        return {"enabled": True, "users": users}

    def db_allowed(self, name):
        """A project file may only own databases in its own namespace.

        Without this a commit could declare `name: otherapp` and Cipi would
        hand this app's user full privileges on another app's database.
        """
        return name == self.app or name.startswith(self.app + "_")

    def v_databases(self, node):
        lst = self.expect_list(node, "databases")
        if lst is None:
            return []
        out, seen = [], set()
        if len(lst) > 50:
            self.err("databases", "at most 50 databases")
            return []
        for i, item in enumerate(lst):
            p = "databases[%d]" % i
            if isinstance(item, str):
                item = {"name": item}
            m = self.expect_map(item, p)
            if m is None:
                continue
            self.unknown_keys(m, {"name", "engine"}, p)
            name = self.as_str(m.get("name"), p + ".name")
            if name is None:
                self.err(p, "'name' is required")
                continue
            if not DB_NAME_RE.match(name):
                self.err(p + ".name",
                         "invalid database name %r (lowercase letters, digits and underscores)" % name)
                continue
            if not self.db_allowed(name):
                self.err(p + ".name",
                         "must be '%s' or start with '%s_' — a project file cannot "
                         "claim databases outside its own namespace" % (self.app, self.app))
                continue
            if name in seen:
                self.err(p + ".name", "duplicate database %r" % name)
                continue
            seen.add(name)
            engine = m.get("engine", "mariadb")
            engine = self.as_str(engine, p + ".engine")
            if engine is None:
                continue
            engine = {"mysql": "mariadb", "postgres": "pgsql", "postgresql": "pgsql"}.get(engine, engine)
            if engine not in ENGINES:
                self.err(p + ".engine", "must be one of %s" % ", ".join(sorted(ENGINES)))
                continue
            out.append({"name": name, "engine": engine})
        return out

    def v_workers(self, node):
        m = self.expect_map(node, "workers")
        if m is None:
            return {}
        self.unknown_keys(m, {"horizon", "reverb", "queues"}, "workers")
        out = {}
        if "horizon" in m:
            b = self.as_bool(m["horizon"], "workers.horizon")
            if b is not None:
                out["horizon"] = b
        if "reverb" in m:
            b = self.as_bool(m["reverb"], "workers.reverb")
            if b is not None:
                out["reverb"] = b
        if "queues" in m:
            lst = self.expect_list(m["queues"], "workers.queues")
            queues, seen = [], set()
            if lst is not None:
                if len(lst) > 20:
                    self.err("workers.queues", "at most 20 queue workers")
                    lst = lst[:20]
                for i, item in enumerate(lst):
                    p = "workers.queues[%d]" % i
                    if isinstance(item, str):
                        item = {"queue": item}
                    q = self.expect_map(item, p)
                    if q is None:
                        continue
                    self.unknown_keys(q, {"queue", "processes", "tries", "timeout"}, p)
                    name = self.as_str(q.get("queue"), p + ".queue")
                    if name is None:
                        self.err(p, "'queue' is required")
                        continue
                    if not QUEUE_RE.match(name):
                        self.err(p + ".queue", "invalid queue name %r" % name)
                        continue
                    if name in seen:
                        self.err(p + ".queue", "duplicate queue %r" % name)
                        continue
                    seen.add(name)
                    entry = {"queue": name}
                    for field, lo, hi, default in (
                        ("processes", 1, 20, 1),
                        ("tries", 1, 100, 3),
                        ("timeout", 10, 86400, 3600),
                    ):
                        if field in q:
                            val = self.as_int(q[field], "%s.%s" % (p, field), lo, hi)
                            if val is None:
                                continue
                            entry[field] = val
                        else:
                            entry[field] = default
                    queues.append(entry)
            out["queues"] = queues
        if out.get("horizon") and out.get("queues"):
            self.err("workers",
                     "horizon and queues are mutually exclusive — Horizon replaces queue:work workers")
        return out

    def v_backup(self, node):
        m = self.expect_map(node, "backup")
        if m is None:
            return {}
        self.unknown_keys(m, {"profiles"}, "backup")
        lst = self.expect_list(m.get("profiles"), "backup.profiles")
        if lst is None:
            return {}
        out, seen = [], set()
        if len(lst) > 10:
            self.err("backup.profiles", "at most 10 profiles per app")
            return {}
        for i, item in enumerate(lst):
            p = "backup.profiles[%d]" % i
            pm = self.expect_map(item, p)
            if pm is None:
                continue
            self.unknown_keys(pm, {
                "name", "scope", "databases", "exclude_databases", "exclude_tables",
                "exclude_paths", "every", "cron", "destinations", "encrypt",
                "keep", "keep_days", "keep_weeks",
            }, p)

            name = self.as_str(pm.get("name"), p + ".name")
            if name is None:
                self.err(p, "'name' is required")
                continue
            if not PROFILE_RE.match(name):
                self.err(p + ".name", "invalid profile name %r" % name)
                continue
            # Same namespacing rule as databases: a project file must not be
            # able to rewrite or delete another app's backup strategy.
            if name != self.app and not name.startswith(self.app + "-"):
                self.err(p + ".name",
                         "must be '%s' or start with '%s-' — a project file cannot "
                         "modify another app's backup profiles" % (self.app, self.app))
                continue
            if name in seen:
                self.err(p + ".name", "duplicate profile %r" % name)
                continue
            seen.add(name)

            prof = {"name": name}

            scope = pm.get("scope", "all")
            scope = self.as_str(scope, p + ".scope")
            if scope is None:
                continue
            if scope not in SCOPES:
                self.err(p + ".scope", "must be one of %s" % ", ".join(sorted(SCOPES)))
                continue
            prof["scope"] = scope

            for field, rx in (("databases", GLOB_RE),
                              ("exclude_databases", GLOB_RE),
                              ("exclude_tables", TABLE_GLOB_RE),
                              ("exclude_paths", EXCL_PATH_RE)):
                if field not in pm:
                    continue
                items = self.expect_list(pm[field], "%s.%s" % (p, field))
                if items is None:
                    continue
                vals = []
                for j, g in enumerate(items):
                    gp = "%s.%s[%d]" % (p, field, j)
                    s = self.as_str(g, gp)
                    if s is None:
                        continue
                    if not rx.match(s):
                        self.err(gp, "invalid pattern %r" % s)
                        continue
                    if field == "exclude_paths" and s in EXCL_PATH_WHOLE:
                        self.err(gp, "%r would leave the whole app out of its backup" % s)
                        continue
                    vals.append(s)
                prof[field] = vals

            if "every" in pm and "cron" in pm:
                self.err(p, "use either 'every' or 'cron', not both")
                continue
            if "every" in pm:
                s = self.as_str(pm["every"], p + ".every")
                if s is None:
                    continue
                mm = EVERY_RE.match(s)
                if not mm:
                    self.err(p + ".every", "expected a value like 30m, 6h or 1d")
                    continue
                num, unit = int(mm.group(1)), mm.group(2)
                if num == 0:
                    self.err(p + ".every", "must be greater than zero")
                    continue
                if unit == "m" and (num > 59 or 60 % num != 0):
                    self.err(p + ".every", "minutes must divide 60 evenly (5m, 10m, 15m, 20m, 30m)")
                    continue
                if unit == "h" and (num > 23 or 24 % num != 0):
                    self.err(p + ".every", "hours must divide 24 evenly (1h, 2h, 3h, 4h, 6h, 8h, 12h)")
                    continue
                if unit == "d" and num > 28:
                    self.err(p + ".every", "at most 28 days")
                    continue
                prof["every"] = s
            elif "cron" in pm:
                s = self.as_str(pm["cron"], p + ".cron")
                if s is None:
                    continue
                if not CRON_RE.fullmatch(s) or len(s.split()) != 5:
                    self.err(p + ".cron",
                             "expected five cron fields using digits and * / , - only")
                    continue
                prof["cron"] = " ".join(s.split())

            if "destinations" in pm:
                items = self.expect_list(pm["destinations"], p + ".destinations")
                if items is None:
                    continue
                dests = []
                for j, d in enumerate(items):
                    dp = "%s.destinations[%d]" % (p, j)
                    s = self.as_str(d, dp)
                    if s is None:
                        continue
                    if s not in DESTINATIONS and not PROFILE_RE.match(s):
                        self.err(dp, "must be local, s3 or the name of an S3 destination "
                                     "(cipi backup destination list)")
                        continue
                    if s not in dests:
                        dests.append(s)
                if not dests:
                    self.err(p + ".destinations", "at least one destination is required")
                    continue
                prof["destinations"] = dests

            if "encrypt" in pm:
                b = self.as_bool(pm["encrypt"], p + ".encrypt")
                if b is not None:
                    prof["encrypt"] = b

            ret = {}
            for field, lo, hi in (("keep", 0, 1000), ("keep_days", 0, 3650), ("keep_weeks", 0, 520)):
                if field in pm:
                    val = self.as_int(pm[field], "%s.%s" % (p, field), lo, hi)
                    if val is not None:
                        ret[field] = val
            if ret and not any(v > 0 for v in ret.values()):
                self.err(p, "retention is all zeros — the profile would grow without bound")
                continue
            if not ret:
                self.err(p, "retention is required — set keep, keep_days or keep_weeks")
                continue
            prof["retention"] = {
                "keep": ret.get("keep", 0),
                "days": ret.get("keep_days", 0),
                "weeks": ret.get("keep_weeks", 0),
            }

            if scope == "db" and prof.get("databases") == []:
                self.err(p, "scope 'db' with an empty databases list would back up nothing")
                continue
            out.append(prof)
        return {"profiles": out}


def main():
    if len(sys.argv) < 3:
        print(json.dumps({"ok": False, "errors": ["usage: yamlval.py <file> <app>"], "warnings": []}))
        return 2
    path, app = sys.argv[1], sys.argv[2]
    try:
        with open(path, "rb") as fh:
            raw = fh.read()
    except OSError as exc:
        print(json.dumps({"ok": False, "errors": ["cannot read %s: %s" % (path, exc)], "warnings": []}))
        return 2

    if len(raw) > MAX_BYTES:
        print(json.dumps({"ok": False,
                          "errors": ["file is larger than %d bytes" % MAX_BYTES],
                          "warnings": []}))
        return 2
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        print(json.dumps({"ok": False, "errors": ["file is not valid UTF-8"], "warnings": []}))
        return 2
    if text.count("\n") > MAX_LINES:
        print(json.dumps({"ok": False,
                          "errors": ["file has more than %d lines" % MAX_LINES],
                          "warnings": []}))
        return 2

    try:
        doc = parse(text)
    except YamlError as exc:
        print(json.dumps({"ok": False, "errors": [str(exc)], "warnings": []}))
        return 1
    except RecursionError:
        print(json.dumps({"ok": False, "errors": ["structure nested too deeply"], "warnings": []}))
        return 1

    v = Validator(app)
    data = v.validate(doc)
    if v.errors:
        print(json.dumps({"ok": False, "errors": v.errors, "warnings": v.warnings}))
        return 1
    print(json.dumps({"ok": True, "data": data, "warnings": v.warnings}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
CIPIYAMLPY
    _yp_rc=$?
    [[ -n "$_yp_copy" ]] && rm -f "$_yp_copy"
    return $_yp_rc
}

# The panel API (www-data) may run `cipi yml plan|apply *` through sudo, and
# that wildcard cannot keep --file= out. Pointed at any other file, the parser
# would quote its lines back in the errors, so --file is not for www-data: the
# API only ever reads the app's own cipi.yml.
_yml_file_arg_allowed() {
    [[ -n "${ARG_file:-}" && "${SUDO_USER:-}" == "www-data" ]] || return 0
    error "--file is not available through the panel API"
    exit 1
}

_yml_resolve() {
    # Sets _YML_FILE and _YML_APP from args. parse_args must already have run.
    local app="${1:-}"
    _yml_file_arg_allowed
    _YML_FILE="${ARG_file:-}"
    if [[ -n "$_YML_FILE" ]]; then
        [[ -f "$_YML_FILE" ]] || { error "File not found: ${_YML_FILE}"; exit 1; }
        [[ -z "$app" ]] && { error "Usage: cipi yml <command> <app> --file=<path>"; exit 1; }
    fi
    [[ -z "$app" ]] && { error "Usage: cipi yml <command> <app> [--file=<path>]"; exit 1; }
    app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    _YML_APP="$app"
    if [[ -z "$_YML_FILE" ]]; then
        _YML_FILE=$(_yml_find_file "$app") || {
            local yenv yname
            yenv=$(_yml_env_label "$app"); yname=$(_yml_default_name "$yenv")
            error "No cipi.yml found for '${app}' (environment: ${yenv})."
            echo "  Looked in /home/${app}/current, htdocs$([[ ! -L "/home/${app}/htdocs/current" ]] || echo ", htdocs/current") and shared for: $(_yml_names_for_env "$yenv" | paste -sd, - | sed 's/,/, /g')"
            echo ""
            echo "  Start from what this server already has:"
            echo "    cipi yml generate ${app} --save"
            echo "    # writes /home/${app}/${yname} — commit that file at the repo root"
            echo "  Or print it:  cipi yml generate ${app} > ${yname}"
            echo "  Or a blank template in this app's namespace:"
            echo "    cipi yml example ${app} > ${yname}"
            echo "  Then commit it to the repository and deploy."
            exit 1
        }
    fi
}

# Validate and leave the parsed document in _YML_DATA.
_yml_load() {
    local quiet="${1:-false}"
    local result
    result=$(_yml_parse "$_YML_FILE" "$_YML_APP") || true
    if [[ "$(echo "$result" | jq -r '.ok')" != "true" ]]; then
        error "cipi.yml is not valid (${_YML_FILE}):"
        echo "$result" | jq -r '.errors[]' | sed 's/^/    /'
        return 1
    fi
    local warns; warns=$(echo "$result" | jq -r '.warnings[]?' 2>/dev/null || true)
    if [[ -n "$warns" && "$quiet" != "true" ]]; then
        echo "$warns" | while IFS= read -r w; do [[ -n "$w" ]] && warn "$w"; done
    fi
    _YML_DATA=$(echo "$result" | jq '.data')
    return 0
}

_yml_validate_cmd() {
    local app="${1:-}"; shift||true
    parse_args "$@"
    _yml_resolve "$app"
    _yml_load || exit 1
    success "cipi.yml is valid (${_YML_FILE})"
    echo ""
    echo -e "  ${DIM}See what applying it would change: ${CYAN}cipi yml plan ${_YML_APP}${NC}"
    echo ""
}

# ── Plan ─────────────────────────────────────────────────────
#
# Every change is computed before anything is touched, so `apply` never
# surprises anyone and `plan` is safe to run on a live server.

_yml_build_plan() {
    local app="$_YML_APP"
    _YML_ACTIONS=()
    _YML_BLOCKERS=()
    _YML_NOTES=()

    # ── PHP version
    local want_php cur_php
    want_php=$(echo "$_YML_DATA" | jq -r '.app.php // empty')
    if [[ -n "$want_php" ]]; then
        cur_php=$(app_get "$app" php)
        if [[ "$want_php" != "$cur_php" ]]; then
            local php_wait=""
            [[ "$(app_get "$app" runtime)" == "node" ]] || php_wait=$(php_ext_pending "$want_php" | paste -sd' ' - || true)
            if ! php_is_installed "$want_php"; then
                _YML_BLOCKERS+=("PHP ${want_php} is not installed — run: cipi php install ${want_php}")
            elif [[ -n "$php_wait" ]]; then
                # Same rule as cipi app edit --php (php_ext_pending_refuse):
                # the app would be live on a PHP without these extensions.
                _YML_BLOCKERS+=("PHP ${want_php} is installed without: ${php_wait} — not in the repository for ${want_php} yet (cipi php upgrade installs them when they are); to move the app anyway: cipi app edit ${app} --php=${want_php} --force")
            else
                _YML_ACTIONS+=("php|${want_php}|PHP ${cur_php} → ${want_php}")
            fi
        fi
    fi

    # ── www ↔ apex canonical redirect. Clearing it must run before the aliases
    # are reconciled (alias_remove refuses an alias the redirect still needs);
    # setting it runs after, so a pair alias declared in the same file exists.
    local want_www cur_www www_action="" www_primary
    want_www=$(echo "$_YML_DATA" | jq -r '.app.www // empty')
    cur_www=$(app_get "$app" www_redirect); [[ "$cur_www" == "to-root" || "$cur_www" == "from-root" ]] || cur_www="none"
    www_primary=$(app_get "$app" domain)
    _www_resolve_pair "$www_primary"
    # The apex for a wildcard primary (the wildcard serves www), otherwise
    # the other half of the pair.
    local www_other; www_other=$(_www_pair_other "$www_primary")
    local aliases_declared=false
    echo "$_YML_DATA" | jq -e 'has("app") and (.app | has("aliases"))' &>/dev/null && aliases_declared=true
    if [[ -n "$want_www" && "$want_www" != "$cur_www" ]]; then
        if [[ "$want_www" != "none" && "$aliases_declared" == true ]] \
             && ! echo "$_YML_DATA" | jq -e --arg d "$www_other" '.app.aliases | index($d) != null' &>/dev/null; then
            _YML_BLOCKERS+=("app.www is '${want_www}', which needs '${www_other}' — add it to app.aliases")
        else
            case "$want_www" in
                to-root)   www_action="www|to-root|www redirect ${WWW_PAIR_HOST} → ${WWW_PAIR_APEX}" ;;
                from-root) www_action="www|from-root|www redirect ${WWW_PAIR_APEX} → ${WWW_PAIR_HOST}" ;;
                none)      www_action="www|none|clear the www redirect (${cur_www})" ;;
            esac
        fi
    fi
    # Aliases declared without the pair while the redirect stays on: alias_remove
    # would refuse halfway through the apply, so stop it at plan time.
    if [[ "$aliases_declared" == true && "$cur_www" != "none" && ( -z "$want_www" || "$want_www" == "$cur_www" ) ]] \
       && ! echo "$_YML_DATA" | jq -e --arg d "$www_other" '.app.aliases | index($d) != null' &>/dev/null; then
        _YML_BLOCKERS+=("app.aliases drops '${www_other}', which the www redirect (${cur_www}) needs — keep it, or set 'app.www: none'")
    fi
    [[ "$want_www" == "none" && -n "$www_action" ]] && _YML_ACTIONS+=("$www_action")

    # ── aliases (declared set replaces the current one)
    if [[ "$aliases_declared" == true ]]; then
        local primary cur_aliases want_aliases a owner
        primary=$(app_get "$app" domain)
        cur_aliases=$(vault_read apps.json | jq -r --arg a "$app" '(.[$a].aliases // [])[]' 2>/dev/null || true)
        want_aliases=$(echo "$_YML_DATA" | jq -r '.app.aliases[]?' 2>/dev/null || true)

        while IFS= read -r a; do
            [[ -n "$a" ]] || continue
            grep -Fxq "$a" <<< "$cur_aliases" && continue
            if [[ "$a" == "$primary" ]]; then
                _YML_BLOCKERS+=("alias '${a}' is already the primary domain of '${app}'")
                continue
            fi
            if domain_is_used_by_other_app "$a" "$app"; then
                _YML_BLOCKERS+=("alias '${a}' already belongs to app '${DOMAIN_USED_BY_APP}'")
                continue
            fi
            if domain_is_used_by_panel "$a"; then
                _YML_BLOCKERS+=("alias '${a}' is the domain of ${DOMAIN_USED_BY_PANEL}")
                continue
            fi
            _YML_ACTIONS+=("alias-add|${a}|add domain alias ${a}")
        done <<< "$want_aliases"

        while IFS= read -r a; do
            [[ -n "$a" ]] || continue
            grep -Fxq "$a" <<< "$want_aliases" && continue
            _YML_ACTIONS+=("alias-remove|${a}|remove domain alias ${a}")
        done <<< "$cur_aliases"
    fi
    [[ "$want_www" != "none" && -n "$www_action" ]] && _YML_ACTIONS+=("$www_action")

    # ── HTTP basic auth. Passwords never have to be in the repository: a user
    # listed by name keeps the password already set on this server, and only a
    # bcrypt / SHA-512 crypt hash is accepted when one is given.
    if echo "$_YML_DATA" | jq -e 'has("app") and (.app | has("basic_auth"))' &>/dev/null; then
        local ba_file="/etc/nginx/cipi-basicauth/${app}.htpasswd" ba_on ba_cur_users
        ba_on=$(app_get "$app" basic_auth)
        ba_cur_users=$(cut -d: -f1 "$ba_file" 2>/dev/null || true)
        if [[ "$(echo "$_YML_DATA" | jq -r '.app.basic_auth.enabled')" == "false" ]]; then
            [[ "$ba_on" == "true" || -f "$ba_file" ]] \
                && _YML_ACTIONS+=("basicauth|off|disable HTTP basic auth")
        else
            local u h cur_h
            while IFS=$'\t' read -r u h; do
                [[ -n "$u" ]] || continue
                if [[ -n "$h" ]]; then
                    cur_h=$(awk -F: -v u="$u" '$1 == u { print substr($0, length(u) + 2); exit }' "$ba_file" 2>/dev/null || true)
                    [[ "$cur_h" == "$h" ]] && continue
                    _YML_ACTIONS+=("basicauth-user|${u}|basic auth user ${u} (password hash from cipi.yml)")
                elif ! grep -Fxq "$u" <<< "$ba_cur_users"; then
                    _YML_BLOCKERS+=("basic auth user '${u}' has no password on this server — set it once with: cipi basicauth enable ${app} --user=${u} (or give a password_hash)")
                fi
            done < <(echo "$_YML_DATA" | jq -r '.app.basic_auth.users[] | "\(.name)\t\(.password_hash // "")"')
            while IFS= read -r u; do
                [[ -n "$u" ]] || continue
                echo "$_YML_DATA" | jq -e --arg u "$u" '.app.basic_auth.users | any(.name == $u)' &>/dev/null && continue
                _YML_ACTIONS+=("basicauth-user-remove|${u}|remove basic auth user ${u}")
            done <<< "$ba_cur_users"
            [[ "$ba_on" != "true" ]] && _YML_ACTIONS+=("basicauth|on|enable HTTP basic auth")
        fi
    fi

    # ── php.ini overrides (app scope only)
    if echo "$_YML_DATA" | jq -e 'has("app") and (.app | has("ini"))' &>/dev/null; then
        local k v cur
        # shellcheck source=/dev/null
        declare -f _ini_normalize_value >/dev/null 2>&1 || source "${CIPI_LIB}/ini.sh"
        while IFS=$'\t' read -r k v; do
            [[ -n "$k" ]] || continue
            # The value is compared as cipi ini stores it (On/Off for flags),
            # so `display_errors: 1` matches a stored "On". A value cipi ini
            # would refuse blocks the plan here, where it can be read, instead
            # of ending the apply halfway.
            if ! ( _ini_validate_value "$k" "$v" ) >/dev/null 2>&1; then
                _YML_BLOCKERS+=("app.ini.${k}: '${v}' is not a value cipi ini accepts — see: cipi ini keys")
                continue
            fi
            v=$(_ini_normalize_value "$k" "$v")
            cur=$(vault_read apps.json | jq -r --arg a "$app" --arg k "$k" '.[$a].ini[$k] // empty')
            [[ "$cur" == "$v" ]] && continue
            _YML_ACTIONS+=("ini|${k}=${v}|php.ini ${k} = ${v}${cur:+ (was ${cur})}")
        done < <(echo "$_YML_DATA" | jq -r '.app.ini // {} | to_entries[] | "\(.key)\t\(.value)"')

        while IFS= read -r k; do
            [[ -n "$k" ]] || continue
            echo "$_YML_DATA" | jq -e --arg k "$k" '.app.ini | has($k)' &>/dev/null && continue
            _YML_ACTIONS+=("ini-unset|${k}|drop php.ini override ${k}")
        done < <(vault_read apps.json | jq -r --arg a "$app" '(.[$a].ini // {}) | keys[]' 2>/dev/null || true)
    fi

    # ── app limits (cipi app limits). Only declared keys are reconciled;
    # undeclared ones keep whatever the server has. The bounds are the CLI's
    # and were already enforced by the validator, so nothing is ever clamped
    # silently on an unattended apply.
    if echo "$_YML_DATA" | jq -e 'has("app") and (.app | has("limits"))' &>/dev/null; then
        local lk lv lcur ldef lpairs=""
        while IFS=$'\t' read -r lk lv; do
            [[ -n "$lk" ]] || continue
            case "$lk" in
                memory_limit)     ldef="256M" ;;
                fpm_max_children) ldef="5" ;;
                request_timeout)  ldef="${APP_REQUEST_TIMEOUT:-300}" ;;
                octane_workers)   ldef="2" ;;
                worker_procs)     ldef="1" ;;
                *) continue ;;
            esac
            lcur=$(vault_read apps.json | jq -r --arg a "$app" --arg k "$lk" '.[$a].limits[$k] // empty')
            [[ -n "$lcur" ]] || lcur="$ldef"
            [[ "$lcur" == "$lv" ]] && continue
            lpairs="${lpairs}${lpairs:+;}${lk}=${lv}"
        done < <(echo "$_YML_DATA" | jq -r '.app.limits | to_entries[] | "\(.key)\t\(.value)"')
        [[ -n "$lpairs" ]] && _YML_ACTIONS+=("limits|${lpairs}|app limits: ${lpairs//;/, }")
    fi

    # ── databases (created, never dropped)
    local name engine
    while IFS=$'\t' read -r name engine; do
        [[ -n "$name" ]] || continue
        if ! db_engine_is_installed "$engine" 2>/dev/null; then
            _YML_BLOCKERS+=("database '${name}' needs ${engine}, which is not installed — run: cipi db install ${engine}")
            continue
        fi
        if db_database_exists "$engine" "$name" 2>/dev/null; then
            continue
        fi
        _YML_ACTIONS+=("db|${name}|${engine}|create database ${name} (${engine})")
    done < <(echo "$_YML_DATA" | jq -r '.databases[]? | "\(.name)\t\(.engine)"')

    # ── workers and scheduler are artisan processes: Laravel apps only. Caught
    # here, because the apply-time helpers exit on a custom/Node app and would
    # stop the whole apply halfway.
    local is_custom_app=false
    [[ "$(app_get "$app" custom)" == "true" ]] && is_custom_app=true
    if [[ "$is_custom_app" == true ]]; then
        echo "$_YML_DATA" | jq -e '(.workers.horizon == true) or ((.workers.queues // []) | length > 0)' &>/dev/null \
            && _YML_BLOCKERS+=("workers.horizon / workers.queues are declared, but '${app}' is not a Laravel app")
        echo "$_YML_DATA" | jq -e '.schedule == true' &>/dev/null \
            && _YML_BLOCKERS+=("schedule is declared, but '${app}' is not a Laravel app")
    fi

    # ── workers
    if [[ "$is_custom_app" != true ]] && echo "$_YML_DATA" | jq -e 'has("workers")' &>/dev/null; then
        # `// empty` cannot be used to read these: jq's alternative operator
        # treats `false` exactly like a missing key, so "horizon: false" used to
        # read back as "not declared" and silently did nothing.
        local want_horizon cur_horizon
        want_horizon=$(echo "$_YML_DATA" | jq -r 'if .workers | has("horizon") then (.workers.horizon|tostring) else "" end')
        cur_horizon=$(app_get "$app" horizon)
        if [[ "$want_horizon" == "true" && "$cur_horizon" != "true" ]]; then
            _YML_ACTIONS+=("horizon|on|enable Horizon")
        elif [[ "$want_horizon" == "false" && "$cur_horizon" == "true" ]]; then
            _YML_ACTIONS+=("horizon|off|disable Horizon (restore queue workers)")
        fi

        # Reverb is independent of Horizon and of the queue workers: it is its
        # own Supervisor program with its own localhost port, so it is only ever
        # on or off here.
        local want_reverb cur_reverb
        want_reverb=$(echo "$_YML_DATA" | jq -r 'if .workers | has("reverb") then (.workers.reverb|tostring) else "" end')
        cur_reverb="false"; [[ -n "$(app_get "$app" reverb)" ]] && cur_reverb="true"
        if [[ "$want_reverb" == "true" && "$cur_reverb" != "true" ]]; then
            if [[ "$(app_get "$app" custom)" == "true" ]]; then
                _YML_BLOCKERS+=("workers.reverb is declared, but '${app}' is a custom app — Reverb is Laravel only")
            else
                _YML_ACTIONS+=("reverb|on|enable Reverb (WebSockets, nginx /app + /apps)")
            fi
        elif [[ "$want_reverb" == "false" && "$cur_reverb" == "true" ]]; then
            _YML_ACTIONS+=("reverb|off|disable Reverb (broadcasting back to its previous driver)")
        fi

        if echo "$_YML_DATA" | jq -e '.workers | has("queues")' &>/dev/null; then
            if [[ "$cur_horizon" == "true" && "$want_horizon" != "false" ]]; then
                _YML_BLOCKERS+=("queue workers are declared but Horizon is enabled — set 'workers.horizon: false' as well")
            else
                local conf="/etc/supervisor/conf.d/${app}.conf" q procs tries timeout cur_progs cur_workers
                cur_progs=$(grep -oE "^\[program:${app}-worker-[^]]+\]" "$conf" 2>/dev/null \
                    | sed "s/^\[program:${app}-worker-//; s/\]$//" || true)
                # processes, tries and timeout as the program carries them: a
                # worker that already matches is not an action (until 5.8.2
                # every declared queue was an "update" on every plan).
                cur_workers=$(_yml_read_workers "$app")
                while IFS=$'\t' read -r q procs tries timeout; do
                    [[ -n "$q" ]] || continue
                    if grep -Fxq "$q" <<< "$cur_progs"; then
                        grep -Fxq "${q}"$'\t'"${procs}"$'\t'"${tries}"$'\t'"${timeout}" <<< "$cur_workers" && continue
                        _YML_ACTIONS+=("worker-sync|${q}|${procs}|${tries}|${timeout}|update queue worker ${q} (${procs} process(es))")
                    else
                        _YML_ACTIONS+=("worker-add|${q}|${procs}|${tries}|${timeout}|add queue worker ${q} (${procs} process(es))")
                    fi
                done < <(echo "$_YML_DATA" | jq -r '.workers.queues[]? | "\(.queue)\t\(.processes)\t\(.tries)\t\(.timeout)"')

                while IFS= read -r q; do
                    [[ -n "$q" ]] || continue
                    echo "$_YML_DATA" | jq -e --arg q "$q" '[.workers.queues[]?.queue] | index($q) != null' &>/dev/null && continue
                    _YML_ACTIONS+=("worker-remove|${q}|remove queue worker ${q}")
                done <<< "$cur_progs"
            fi
        fi
    fi

    # ── scheduler
    local want_sched cur_sched
    want_sched=$(echo "$_YML_DATA" | jq -r 'if has("schedule") then (.schedule|tostring) else "" end')
    if [[ -n "$want_sched" && "$is_custom_app" != true ]]; then
        cur_sched="true"
        # The managed lines (# cipi-yml) are the file's own crons, not the scheduler.
        crontab -u "$app" -l 2>/dev/null | grep -v '# cipi-yml$' | grep -q '^\* \* \* \* \*.*schedule:run' || cur_sched="false"
        [[ "$want_sched" != "$cur_sched" ]] \
            && _YML_ACTIONS+=("schedule|${want_sched}|turn Laravel scheduler ${want_sched/true/on}${want_sched/false/off}")
    fi

    # ── search (Meilisearch for Laravel Scout). Installing the engine is a
    # server-wide decision and stays with root (cipi search install); the file
    # only turns this app's scoped key on or off. Indexes are never dropped
    # from a commit — they stay until: cipi search disable <app> --purge-indexes
    local want_search
    want_search=$(echo "$_YML_DATA" | jq -r 'if has("search") then (.search|tostring) else "" end')
    if [[ -n "$want_search" ]]; then
        local cur_search="false"
        [[ "$(app_get "$app" search)" == "true" ]] && cur_search="true"
        if [[ "$want_search" == "true" && "$cur_search" != "true" ]]; then
            if [[ "$(app_get "$app" custom)" == "true" ]]; then
                _YML_BLOCKERS+=("search is declared, but '${app}' is a custom app — search is for Laravel Scout")
            elif ! declare -f _search_installed >/dev/null 2>&1 || ! _search_installed; then
                _YML_BLOCKERS+=("search is declared, but Meilisearch is not installed — run: cipi search install")
            elif ! _search_running; then
                _YML_BLOCKERS+=("search is declared, but Meilisearch is not running — run: cipi service start meilisearch")
            else
                _YML_ACTIONS+=("search|on|enable search (Meilisearch, indexes ${app}-*)")
            fi
        elif [[ "$want_search" == "false" && "$cur_search" == "true" ]]; then
            _YML_ACTIONS+=("search|off|disable search (indexes ${app}-* are kept)")
        fi
    fi

    # ── deploy branch (cipi app edit --branch): which branch the app deploys,
    # from the next deploy on. Any app with a repository, custom ones included;
    # an SFTP-only app has nothing to point at a branch.
    if echo "$_YML_DATA" | jq -e '.deploy | has("branch")' &>/dev/null; then
        local br_want br_cur
        br_want=$(echo "$_YML_DATA" | jq -r '.deploy.branch')
        br_cur=$(app_get "$app" branch)
        if [[ -z "$(app_get "$app" repository)" ]]; then
            _YML_BLOCKERS+=("deploy.branch is declared, but '${app}' has no git repository (SFTP only) — cipi app edit ${app} --repository=<SSH-URL>")
        elif [[ "$br_want" != "$br_cur" ]]; then
            _YML_ACTIONS+=("deploy-branch|${br_want}|deploy branch: ${br_cur:-none} → ${br_want} (from the next deploy)")
        fi
    fi

    # ── deploy recipe options (cipi app deploy-config): the same names, the
    # pre-deploy snapshot and the asset build included. Only declared keys are
    # reconciled. Custom apps have no zero-downtime recipe, and a Node recipe
    # has no artisan hooks (its build is node.build) — both are caught here so
    # apply never regenerates a deploy.php that cannot exist.
    if echo "$_YML_DATA" | jq -e '.deploy | (has("keep_releases") or has("migrate") or has("optimize")
            or has("storage_link") or has("queue_restart") or has("horizon_terminate")
            or has("extra_artisan") or has("predeploy_snapshot") or has("node_build")
            or has("build_timeout") or has("step_timeout"))' &>/dev/null; then
        local is_node_app=false
        [[ "$(app_get "$app" runtime)" == "node" ]] && is_node_app=true
        if [[ "$is_custom_app" == true ]]; then
            _YML_BLOCKERS+=("deploy recipe options are declared, but '${app}' is a custom app — it has no zero-downtime deploy.php recipe")
        elif [[ "$is_node_app" == true ]] && echo "$_YML_DATA" | jq -e '.deploy | has("node_build")' &>/dev/null; then
            _YML_BLOCKERS+=("deploy.node_build is the asset build of a Laravel app — '${app}' is a Node app: declare its build as node.build")
        elif [[ "$is_node_app" == true ]] && echo "$_YML_DATA" | jq -e '.deploy | (has("migrate") or has("optimize")
                or has("storage_link") or has("queue_restart") or has("horizon_terminate") or has("extra_artisan"))' &>/dev/null; then
            _YML_BLOCKERS+=("deploy.migrate/optimize/storage_link/queue_restart/horizon_terminate/extra_artisan are artisan hooks, but '${app}' is a Node app — only deploy.keep_releases, deploy.build_timeout, deploy.step_timeout and deploy.predeploy_snapshot apply")
        else
            local dc_pairs="" dc_want dc_cur dc_f
            dc_want=$(echo "$_YML_DATA" | jq -r '.deploy.keep_releases // empty')
            if [[ -n "$dc_want" ]]; then
                dc_cur=$(_deploy_cfg_keep_releases "$app")
                [[ "$dc_want" != "$dc_cur" ]] && dc_pairs="keep_releases=${dc_want}"
            fi
            for dc_f in build step; do
                dc_want=$(echo "$_YML_DATA" | jq -r --arg f "${dc_f}_timeout" '.deploy[$f] // empty')
                [[ -n "$dc_want" ]] || continue
                dc_cur=$(_yml_deploy_timeout "$app" "$dc_f")
                [[ "$dc_want" != "$dc_cur" ]] && dc_pairs="${dc_pairs}${dc_pairs:+;}${dc_f}_timeout=${dc_want}"
            done
            for dc_f in migrate optimize storage_link queue_restart horizon_terminate; do
                dc_want=$(echo "$_YML_DATA" | jq -r --arg f "$dc_f" 'if .deploy | has($f) then (.deploy[$f]|tostring) else "" end')
                [[ -n "$dc_want" ]] || continue
                dc_cur=$(_deploy_cfg_bool "$app" "deploy_${dc_f}" true)
                [[ "$dc_want" != "$dc_cur" ]] && dc_pairs="${dc_pairs}${dc_pairs:+;}${dc_f}=${dc_want}"
            done
            dc_want=$(echo "$_YML_DATA" | jq -r 'if .deploy | has("predeploy_snapshot") then (.deploy.predeploy_snapshot|tostring) else "" end')
            if [[ -n "$dc_want" ]]; then
                dc_cur=$(_deploy_cfg_bool "$app" predeploy_snapshot false)
                [[ "$dc_want" != "$dc_cur" ]] && dc_pairs="${dc_pairs}${dc_pairs:+;}predeploy_snapshot=${dc_want}"
            fi
            if echo "$_YML_DATA" | jq -e '.deploy | has("extra_artisan")' &>/dev/null; then
                dc_want=$(echo "$_YML_DATA" | jq -c '.deploy.extra_artisan')
                dc_cur=$(vault_read apps.json | jq -c --arg a "$app" '.[$a].extra_artisan // []')
                [[ "$dc_want" != "$dc_cur" ]] \
                    && dc_pairs="${dc_pairs}${dc_pairs:+;}extra_artisan=$(jq -r 'join(",")' <<< "$dc_want")"
            fi
            [[ -n "$dc_pairs" ]] && _YML_ACTIONS+=("deploy-cfg|${dc_pairs}|deploy config: ${dc_pairs//;/, } (deploy.php regenerated)")
            # Its own action: a build command may hold ';' and '=', the
            # separators of the deploy-cfg pairs. Apply reads it from the data.
            if echo "$_YML_DATA" | jq -e '.deploy | has("node_build")' &>/dev/null; then
                dc_want=$(echo "$_YML_DATA" | jq -r '.deploy.node_build')
                dc_cur=$(app_get "$app" node_build)
                if [[ "$dc_want" != "$dc_cur" ]]; then
                    if [[ -z "$dc_want" ]]; then
                        _YML_ACTIONS+=("node-build||asset build: none (was: ${dc_cur}) — from the next deploy")
                    else
                        _YML_ACTIONS+=("node-build||asset build: ${dc_want} — from the next deploy")
                    fi
                fi
            fi
        fi
    fi

    # ── shared directories beyond the type's (cipi app edit --shared-dirs).
    # A Node app declares its own as node.shared_dirs; a custom app has none.
    if echo "$_YML_DATA" | jq -e '.deploy | has("shared_dirs")' &>/dev/null; then
        local sd_kind sd_want sd_clean sd_cur
        sd_kind=$(shared_kind_of_app "$app")
        sd_want=$(echo "$_YML_DATA" | jq -r '.deploy.shared_dirs // ""')
        case "$sd_kind" in
            node)   _YML_BLOCKERS+=("deploy.shared_dirs is for apps with PHP's recipes — '${app}' is a Node app: declare them as node.shared_dirs") ;;
            custom) _YML_BLOCKERS+=("deploy.shared_dirs is declared, but '${app}' is a custom app — it has no releases") ;;
            *)
                if sd_clean=$(shared_dirs_clean "$sd_kind" "$sd_want" "$(app_get "$app" docroot)" 2>&1); then
                    sd_cur=$(app_get "$app" shared_dirs)
                    [[ "$sd_clean" != "$sd_cur" ]] \
                        && _YML_ACTIONS+=("shared-dirs||shared directories: ${sd_clean:-only what the type shares} — from the next deploy")
                else
                    _YML_BLOCKERS+=("deploy.shared_dirs: $(printf '%s' "$sd_clean" | sed 's/\x1b\[[0-9;]*m//g; s/^\[ERROR\] //' | head -n 1)")
                fi ;;
        esac
    fi

    # ── force HTTPS (cipi ssl force). Only ever turned on from the file: no
    # cipi command turns the redirect back off, so a 'false' against an app
    # already forced is refused instead of silently ignored.
    if echo "$_YML_DATA" | jq -e '.ssl | has("force_https")' &>/dev/null; then
        local want_force cur_force
        want_force=$(echo "$_YML_DATA" | jq -r '.ssl.force_https | tostring')
        cur_force="false"; [[ "$(app_get "$app" force_https)" == "true" ]] && cur_force="true"
        if [[ "$want_force" == "true" && "$cur_force" != "true" ]]; then
            local ssl_cert; ssl_cert=$(domain_cert_name "$(app_get "$app" domain)")
            if [[ ! -d "/etc/letsencrypt/live/${ssl_cert}" ]]; then
                _YML_BLOCKERS+=("ssl.force_https needs a certificate for '$(app_get "$app" domain)' — run: cipi ssl install ${app}")
            else
                _YML_ACTIONS+=("sslforce||force the HTTP → HTTPS redirect")
            fi
        elif [[ "$want_force" == "false" && "$cur_force" == "true" ]]; then
            _YML_BLOCKERS+=("ssl.force_https is 'false' but the redirect is already forced — no cipi command disables it; remove the key instead")
        fi
    fi

    # ── env.required — a gate, not a change: every declared variable must
    # already be set (non-empty) in the app's .env. Only names ever appear in
    # the repository; the values stay on the server.
    if echo "$_YML_DATA" | jq -e '.env.required | length > 0' &>/dev/null; then
        local envf="" env_cand ek env_missing=0 env_total=0
        for env_cand in "/home/${app}/shared/.env" "/home/${app}/htdocs/.env" "/home/${app}/current/.env" "/home/${app}/htdocs/current/.env"; do
            [[ -f "$env_cand" ]] && { envf="$env_cand"; break; }
        done
        # Read as the app user (app_as in common.sh), once.
        local env_text=""
        [[ -n "$envf" ]] && { env_text=$(app_read "$app" "$envf") || env_text=""; }
        while IFS= read -r ek; do
            [[ -n "$ek" ]] || continue
            ((env_total++)) || true
            if [[ -z "$envf" ]] || ! grep -qE "^${ek}=..*" <<< "$env_text"; then
                _YML_BLOCKERS+=("env.required: ${ek} is not set in the app's .env — set it once with: cipi app env ${app}")
                ((env_missing++)) || true
            fi
        done < <(echo "$_YML_DATA" | jq -r '.env.required[]')
        (( env_missing == 0 )) && _YML_NOTES+=("env.required: all ${env_total} variable(s) are set")
    fi

    # ── scheduled commands (crons:)
    _yml_plan_crons

    # ── healthcheck
    if echo "$_YML_DATA" | jq -e 'has("health")' &>/dev/null; then
        local h_enabled h_url h_expect h_grace h_pd h_rb
        # `// true` would read an explicit `enabled: false` as true (jq treats
        # false as empty) — has() is the correct "default true", as below.
        h_enabled=$(echo "$_YML_DATA" | jq -r 'if .health | has("enabled") then (.health.enabled|tostring) else "true" end')
        if [[ "$h_enabled" == "false" ]]; then
            [[ -n "$(app_get "$app" health_url)" ]] \
                && _YML_ACTIONS+=("health-unset||remove the healthcheck")
        else
            h_url=$(echo "$_YML_DATA" | jq -r '.health.url // empty')
            h_expect=$(echo "$_YML_DATA" | jq -r '.health.expect // 200')
            h_grace=$(echo "$_YML_DATA" | jq -r '.health.grace // empty')
            h_pd=$(echo "$_YML_DATA" | jq -r 'if .health | has("postdeploy") then (.health.postdeploy|tostring) else "true" end')
            h_rb=$(echo "$_YML_DATA" | jq -r 'if .health | has("rollback_on_unhealthy") then (.health.rollback_on_unhealthy|tostring) else "false" end')

            if ! _yml_url_belongs_to_app "$app" "$h_url"; then
                _YML_BLOCKERS+=("health.url '${h_url}' is not one of this app's domains — a project file cannot aim the server's prober elsewhere")
            else
                local cur_url cur_expect cur_grace cur_pd cur_rb
                cur_url=$(app_get "$app" health_url)
                cur_expect=$(app_get "$app" health_expect); [[ -n "$cur_expect" ]] || cur_expect=200
                cur_grace=$(app_get "$app" health_grace)
                cur_pd="true";  [[ "$(app_get "$app" health_postdeploy)" == "false" ]] && cur_pd="false"
                cur_rb="false"; [[ "$(app_get "$app" health_rollback)" == "true" ]] && cur_rb="true"
                if [[ "$cur_url" != "$h_url" || "$cur_expect" != "$h_expect" \
                      || "$cur_grace" != "$h_grace" || "$cur_pd" != "$h_pd" || "$cur_rb" != "$h_rb" ]]; then
                    local desc="healthcheck ${h_url} (expect ${h_expect}"
                    [[ -n "$h_grace" ]] && desc="${desc}, grace ${h_grace}s"
                    [[ "$h_pd" == "false" ]] && desc="${desc}, no post-deploy check"
                    [[ "$h_rb" == "true" ]] && desc="${desc}, AUTO-ROLLBACK on failure"
                    desc="${desc})"
                    _YML_ACTIONS+=("health|${h_url}|${h_expect}|${h_grace}|${h_pd}|${h_rb}|${desc}")
                fi
            fi
        fi
    fi

    # ── redirects and prefix proxies (lib/routes.sh)
    _yml_plan_routes

    # ── Node settings: applied by the deploy itself, before the build
    _yml_plan_node

    # ── post-deploy steps (run after every deploy — not server state to reconcile)
    if echo "$_YML_DATA" | jq -e '.deploy.post | length > 0' &>/dev/null; then
        local n on_fail step_line run argc
        n=$(echo "$_YML_DATA" | jq '.deploy.post | length')
        on_fail=$(echo "$_YML_DATA" | jq -r '.deploy.post_on_failure // "warn"')
        _YML_NOTES+=("${n} post-deploy step(s) will run after every successful deploy (post_on_failure: ${on_fail})")
        while IFS= read -r step_line; do
            [[ -n "$step_line" ]] || continue
            run=$(echo "$step_line" | jq -r '.run')
            argc=$(echo "$step_line" | jq -r '[.argv[]?] | join(" ")')
            _YML_NOTES+=("  → ${run} ${argc}")
        done < <(echo "$_YML_DATA" | jq -c '.deploy.post[]?')
    fi

    # ── backup profiles
    # The declared list is what this file wants: profiles it created earlier
    # (the app's backup_profiles) and no longer declares are removed. Profiles
    # made with `cipi backup profile add` are never touched unless declared.
    # ── aws: SES and S3 (lib/aws.sh). Without the key nothing changes; with it,
    # what it leaves out is detached — never deleted.
    if echo "$_YML_DATA" | jq -e 'has("aws") and .aws != null' &>/dev/null; then
        # shellcheck source=/dev/null
        declare -f _aws_yml_plan >/dev/null 2>&1 || source "${CIPI_LIB}/aws.sh"
        _aws_yml_plan "$app" "$(echo "$_YML_DATA" | jq -c '.aws')"
    fi
    # ── serverless: Lambda (lib/serverless.sh). Without the key nothing
    # changes; serverless: false turns it off.
    if echo "$_YML_DATA" | jq -e 'has("serverless") and .serverless != null' &>/dev/null; then
        # shellcheck source=/dev/null
        declare -f _sls_yml_plan >/dev/null 2>&1 || source "${CIPI_LIB}/serverless.sh"
        _sls_yml_plan "$app" "$(echo "$_YML_DATA" | jq -c '.serverless')"
    fi

    if echo "$_YML_DATA" | jq -e 'has("backup")' &>/dev/null; then
        local pname dests d needs_s3=false configured=true
        _bk_configured || configured=false
        while IFS= read -r pname; do
            [[ -n "$pname" ]] || continue
            dests=$(_yml_backup_destinations "$pname")
            # Any name but local is a destination added with `cipi backup
            # destination add` (an S3 bucket or an SFTP server): it must exist here.
            while IFS= read -r d; do
                [[ -n "$d" && "$d" != "local" ]] || continue
                needs_s3=true
                [[ "$configured" == true ]] || continue
                if ! _bk_s3_exists "$d"; then
                    _YML_BLOCKERS+=("backup profile '${pname}' targets destination '${d}', which is not configured on this server — run: cipi backup destination add ${d} --bucket=... , or use destinations: [local]")
                fi
            done <<< "$dests"
        done < <(echo "$_YML_DATA" | jq -r '.backup.profiles[]?.name')

        if [[ "$configured" != true ]]; then
            if [[ "$needs_s3" == true ]]; then
                _YML_BLOCKERS+=("backup profiles target a destination other than local but backup is not set up — run: cipi backup configure, then cipi backup destination add <name>; or use destinations: [local]")
            elif echo "$_YML_DATA" | jq -e '(.backup.profiles // []) | length > 0' &>/dev/null; then
                # Nothing to choose for a copy on this server: the defaults of
                # `cipi backup configure`, no profile added.
                _YML_ACTIONS+=("backup-init||backup: local copies only, in ${BACKUP_DEFAULT_LOCAL} (cipi backup destination add adds an S3 bucket or an SFTP server)")
            fi
        fi

        while IFS= read -r pname; do
            [[ -n "$pname" ]] || continue
            if _bk_profile_exists "$pname"; then
                # Only when the stored profile differs from what the file asks.
                local bk_want="" bk_cur
                bk_want=$(_yml_backup_profile_desired "$pname" 2>/dev/null | jq -S -c . 2>/dev/null) || bk_want=""
                bk_cur=$(_bk_profile_json "$pname" | jq -S -c . 2>/dev/null)
                [[ -n "$bk_want" && "$bk_want" == "$bk_cur" ]] && continue
                _YML_ACTIONS+=("backup-profile|${pname}|update backup profile ${pname}")
            else
                _YML_ACTIONS+=("backup-profile|${pname}|create backup profile ${pname} ($(_yml_backup_destinations "$pname" | paste -sd, -))")
            fi
        done < <(echo "$_YML_DATA" | jq -r '.backup.profiles[]?.name')

        local owned
        while IFS= read -r owned; do
            [[ -n "$owned" ]] || continue
            [[ "$owned" == "$app" || "$owned" == "${app}-"* ]] || continue
            echo "$_YML_DATA" | jq -e --arg n "$owned" '(.backup.profiles // []) | any(.name == $n)' &>/dev/null && continue
            if _bk_profile_exists "$owned"; then
                _YML_ACTIONS+=("backup-profile-remove|${owned}|remove backup profile ${owned} (no longer in cipi.yml — $(_bk_orphan_note "$owned"))")
            else
                _YML_ACTIONS+=("backup-profile-forget|${owned}|drop ${owned} from this app's backup list (the profile is already gone)")
            fi
        done < <(vault_read apps.json | jq -r --arg a "$app" '(.[$a].backup_profiles // [])[]' 2>/dev/null || true)
    fi
}

# Where a declared profile writes, one destination per line: what the file
# says, else what the profile already has, else S3 when a bucket is
# configured and this server otherwise — never a destination that cannot work.
_yml_backup_destinations() {
    local pname="$1" d
    d=$(echo "$_YML_DATA" | jq -r --arg n "$pname" '.backup.profiles[] | select(.name == $n) | .destinations[]?' 2>/dev/null || true)
    [[ -z "$d" ]] && _bk_configured && _bk_profile_exists "$pname" \
        && d=$(_bk_profile_json "$pname" | jq -r '.destinations[]?' 2>/dev/null || true)
    if [[ -z "$d" ]]; then
        if _bk_configured && _bk_has_s3; then d="s3"; else d="local"; fi
    fi
    printf '%s\n' "$d"
}

# The `every:` shorthand as one cron expression — the exact reverse of
# _yml_cron_to_every, so generate and apply round-trip.
_yml_every_to_cron() {
    local every="$1"
    [[ "$every" =~ ^([0-9]+)([mhd])$ ]] || return 1
    local n="${BASH_REMATCH[1]}" unit="${BASH_REMATCH[2]}"
    case "$unit" in
        m) if [[ "$n" == "1" ]]; then echo "* * * * *"; else echo "*/${n} * * * *"; fi ;;
        h) if [[ "$n" == "1" ]]; then echo "0 * * * *"; else echo "0 */${n} * * *"; fi ;;
        d) if [[ "$n" == "1" ]]; then echo "0 2 * * *"; else echo "0 2 */${n} * *"; fi ;;
    esac
}

# Scheduled commands. The declared list replaces the cron entries Cipi manages
# for this file — every line tagged '# cipi-yml' in the app user's crontab —
# and never touches the rest of the crontab (the Laravel scheduler line
# included). The commands go through the same allowlisted runners as
# deploy.post, validated by the parser, so a crontab line can never carry a
# free-form shell command from the repository.
_yml_plan_crons() {
    local app="$_YML_APP"
    _YML_CRONS_WANT=""
    _YML_CRONS_SYNC=false
    echo "$_YML_DATA" | jq -e 'has("crons")' &>/dev/null || return 0

    # artisan needs a Laravel app; caught here so apply cannot fail every run.
    if [[ "$(app_get "$app" custom)" == "true" || "$(app_get "$app" runtime)" == "node" ]] \
       && echo "$_YML_DATA" | jq -e '[.crons[]?.run] | index("artisan") != null' &>/dev/null; then
        _YML_BLOCKERS+=("crons: artisan entries are declared, but '${app}' is not a Laravel app")
        return 0
    fi

    local lines current n
    lines=$(_yml_crons_lines "$app")

    current=$(crontab -u "$app" -l 2>/dev/null | grep '# cipi-yml$' || true)
    [[ "$lines" == "$current" ]] && return 0
    _YML_CRONS_WANT="$lines"
    _YML_CRONS_SYNC=true
    n=$(echo "$_YML_DATA" | jq '.crons | length')
    if (( n == 0 )); then
        _YML_ACTIONS+=("crons||remove the managed cron entries")
    else
        _YML_ACTIONS+=("crons||scheduled commands — ${n} managed cron entr$( ((n==1)) && echo y || echo ies )")
    fi
}

# The crontab lines the file asks for, with the app's PHP version as it is
# when this runs: the plan builds them to compare, apply builds them again to
# write, after an earlier `php` action may have changed the version.
_yml_crons_lines() {
    local app="$1" php_ver wd lines="" entry sched run cmd
    php_ver=$(app_get "$app" php)
    wd=$(_yml_post_deploy_workdir "$app")
    while IFS= read -r entry; do
        [[ -n "$entry" ]] || continue
        sched=$(jq -r '.cron // empty' <<< "$entry")
        [[ -n "$sched" ]] || sched=$(_yml_every_to_cron "$(jq -r '.every' <<< "$entry")") || continue
        run=$(jq -r '.run' <<< "$entry")
        local -a argv=()
        mapfile -t argv < <(jq -r '.argv[]?' <<< "$entry")
        # Every word was validated against the deploy.post charsets: no quotes,
        # no ';', no '%' (special to cron), so the line is safe to embed as is.
        if [[ "$run" == "artisan" ]]; then
            cmd="/usr/bin/php${php_ver} artisan ${argv[*]}"
        else
            cmd="${run} ${argv[*]}"
        fi
        lines+="${sched} cd ${wd} && env PATH=/usr/local/bin:/usr/bin:/bin CI=true ${cmd} >> /home/${app}/logs/cron.log 2>&1 # cipi-yml"$'\n'
    done < <(echo "$_YML_DATA" | jq -c '.crons[]?')
    printf '%s' "${lines%$'\n'}"
}

# `node:` is not reconciled by apply: the recipe of the next deploy reads it from
# the release it is deploying (cipi yml node-sync), so a commit is built with the
# settings it carries. The plan says what that deploy will change.
_yml_plan_node() {
    local app="$_YML_APP" nj want errf line
    echo "$_YML_DATA" | jq -e 'has("node")' &>/dev/null || return 0
    declare -f _node_desired_from_yml >/dev/null 2>&1 || source "${CIPI_LIB}/node.sh"
    if [[ "$(app_get "$app" runtime)" != "node" ]]; then
        _YML_BLOCKERS+=("node: is declared, but '${app}' is not a Node app (create one with: cipi app create --node=…)")
        return 0
    fi
    nj=$(echo "$_YML_DATA" | jq -c '.node')
    errf=$(mktemp)
    if ! want=$(_node_desired_from_yml "$app" "$nj" 2>"$errf"); then
        _YML_BLOCKERS+=("$(sed -e 's/\x1b\[[0-9;]*m//g' -e 's/^\[ERROR\] //' "$errf" | paste -sd' ' -)")
        rm -f "$errf"; return 0
    fi
    rm -f "$errf"
    local ver; ver=$(jq -r '.node_version' <<< "$want")
    if ! node_is_installed "$ver"; then
        _YML_BLOCKERS+=("node.version ${ver} is not installed — run: cipi node install ${ver}")
    fi
    local changes; changes=$(_node_desired_diff "$app" "$want")
    [[ -n "$changes" ]] || return 0
    if [[ "$(app_get "$app" yml_auto)" != "true" ]]; then
        _YML_NOTES+=("node: ignored until 'cipi yml auto ${app} on' — deploys use the server's settings")
        return 0
    fi
    _YML_NOTES+=("node settings change on the next deploy, before the build:")
    while IFS= read -r line; do
        [[ -z "$line" ]] || _YML_NOTES+=("  → ${line}")
    done <<< "$changes"
}

# cipi yml node-sync <app> <release> [--finalize] — run by the Node recipe
# (sudo, granted only by `cipi yml auto <app> on`).
#   without --finalize: right after checkout, read `node:` from the cipi.yml of
#     <release> and update the app (apps.json, build script, blue/green state,
#     ~/.deployer/node.json) so this deploy installs, builds and starts with it;
#   --finalize: after `current` moved, regenerate the vhost when the mode or the
#     output changed, and retire the SSR slots when the app is no longer SSR.
# Exit 0 with nothing to do; exit 1 fails the deploy (e.g. a Node major that is
# not installed), before anything was built.
_yml_node_sync_cmd() {
    local app="${1:-}" release="${2:-}"; shift 2 2>/dev/null || true
    parse_args "$@"
    [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] && app_exists "$app" \
        || { error "Usage: cipi yml node-sync <app> <release> [--finalize]"; exit 2; }
    if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" && "$SUDO_USER" != "$app" ]]; then
        error "${SUDO_USER} cannot sync ${app}"; exit 2
    fi
    # shellcheck source=/dev/null
    declare -f _node_desired_from_yml >/dev/null 2>&1 || source "${CIPI_LIB}/node.sh"
    declare -f _create_nginx_vhost >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
    [[ "$(app_get "$app" runtime)" == "node" ]] || { error "'${app}' is not a Node app"; exit 2; }
    release=$(realpath -e "$release" 2>/dev/null || true)
    [[ "$release" =~ ^/home/${app}/releases/[0-9]+$ && -d "$release" ]] \
        || { error "not a release of ${app}"; exit 2; }
    [[ "$(app_get "$app" yml_auto)" == "true" ]] || return 0

    if [[ "${ARG_finalize:-}" == "true" ]]; then
        [[ "$(app_get "$app" node_vhost_pending)" == "true" ]] || return 0
        echo "[cipi.yml] nginx follows node.mode=$(app_get "$app" node_mode)"
        _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
        _nginx_reapply_ssl "$app" || { error "nginx refused the regenerated vhost"; exit 1; }
        if [[ "$(app_get "$app" node_mode)" != "ssr" && -n "$(app_get "$app" node_ports)" ]]; then
            node_app_cleanup "$app"
            reload_nginx >/dev/null 2>&1 || true
            app_unset "$app" node_ports
            _node_state_write "$app"
        fi
        app_unset "$app" node_vhost_pending
        return 0
    fi

    local f="" c
    while IFS= read -r c; do
        [[ -f "${release}/${c}" ]] && { f="${release}/${c}"; break; }
    done < <(_yml_names_for_env "$(_yml_env_label "$app")")
    [[ -n "$f" ]] || return 0
    local result; result=$(_yml_parse "$f" "$app") || true
    if [[ "$(jq -r '.ok' <<< "$result" 2>/dev/null)" != "true" ]]; then
        warn "[cipi.yml] not valid — node settings stay as they are (cipi yml validate ${app})"
        return 0
    fi
    jq -e '.data | has("node")' <<< "$result" &>/dev/null || return 0

    local want
    want=$(_node_desired_from_yml "$app" "$(jq -c '.data.node' <<< "$result")") || exit 1
    local ver; ver=$(jq -r '.node_version' <<< "$want")
    node_is_installed "$ver" || { error "[cipi.yml] node.version ${ver} is not installed on this server — run: cipi node install ${ver}"; exit 1; }
    # A recipe written before shared directories would build and publish
    # without linking them, and the files written to this release would go with it.
    # Looked at on every deploy, not only on the one that changes the setting.
    if [[ -n "$(jq -r '.node_shared_dirs' <<< "$want")" ]] \
        && ! grep -qE "^ +'node:shared'," <<< "$(app_read "$app" "/home/${app}/.deployer/deploy.php" || true)"; then
        error "[cipi.yml] node.shared_dirs needs the current deploy recipe — run once: cipi app edit ${app} --shared-dirs=$(jq -r '.node_shared_dirs' <<< "$want")"; exit 1
    fi
    local changes; changes=$(_node_desired_diff "$app" "$want")
    [[ -n "$changes" ]] || return 0

    local old_mode old_output new_mode
    old_mode=$(app_get "$app" node_mode); old_output=$(app_get "$app" node_output)
    new_mode=$(jq -r '.node_mode' <<< "$want")
    if [[ "$new_mode" == "ssr" && -z "$(app_get "$app" node_ports)" ]]; then
        local ports; ports=$(_node_allocate_ports) || { error "No two free ports in ${NODE_PORT_MIN}–${NODE_PORT_MAX}"; exit 1; }
        app_set_json "$app" node_ports "$(jq -nc --arg p "$ports" '$p | split(" ") | map(tonumber)')"
    fi
    local k v
    for k in node_mode node_version node_build node_start node_output node_health node_framework node_shared_dirs; do
        v=$(jq -r --arg k "$k" '.[$k] // ""' <<< "$want")
        if [[ -n "$v" ]]; then app_set "$app" "$k" "$v"; else app_unset "$app" "$k"; fi
    done
    [[ "$new_mode" == "ssr" ]] && app_unset "$app" node_output
    if [[ "$new_mode" != "$old_mode" || ( "$new_mode" != "ssr" && "$(app_get "$app" node_output)" != "$old_output" ) ]]; then
        app_set "$app" node_vhost_pending "true"
    fi
    _sync_node_build_script "$app"
    _node_state_write "$app"
    _node_recipe_config_write "$app"
    app_sed "$app" "/home/${app}/.bashrc" "s|${NODE_ROOT}/[0-9]*/bin|${NODE_ROOT}/${ver}/bin|" 2>/dev/null || true

    local line
    while IFS= read -r line; do echo "[cipi.yml] node ${line}"; done <<< "$changes"
    log_action "YML NODE SYNC: ${app} release=$(basename "$release") $(paste -sd';' - <<< "$changes")"
    cipi_notify \
        "Cipi cipi.yml node settings: ${app} on $(hostname)" \
        "The deploy of '${app}' picked up node settings from cipi.yml.\n\nServer: $(hostname)\nApp: ${app}\nRelease: $(basename "$release")\n\n${changes}\n\nTime: $(notify_now)" \
        yml_apply
    return 0
}

# Validate the declared routes through the same builders `cipi redirect` and
# `cipi proxy` use, against the rule set as it will be after the apply — so a
# redirect and a proxy declared on the same prefix collide here, not in nginx.
# Leaves the target state in _YML_ROUTES_WANT for the apply.
_yml_plan_routes() {
    local app="$_YML_APP"
    _YML_ROUTES_WANT=""
    echo "$_YML_DATA" | jq -e 'has("redirect") or has("redirects") or has("proxies")' &>/dev/null || return 0

    local cur rules errf rule i n msg ok=true
    cur=$(vault_read apps.json | jq -c --arg a "$app" '{
        redirect: (.[$a].redirect // null),
        redirects: ((.[$a].redirects // []) | sort_by(.from)),
        proxies: ((.[$a].proxies // []) | sort_by(.prefix))}')
    rules=$(jq -c --argjson d "$_YML_DATA" '{
        redirects: (if $d | has("redirects") then $d.redirects else .redirects end),
        proxies:   (if $d | has("proxies")   then $d.proxies   else .proxies   end)}' <<< "$cur")
    errf=$(mktemp)

    # Reads the builder's refusal back as one line, without colour codes.
    _yml_route_err() { sed -e 's/\x1b\[[0-9;]*m//g' -e 's/^\[ERROR\] //' "$errf" | paste -sd' ' -; }

    local want_redirect want_redirects="[]" want_proxies="[]"
    want_redirect=$(jq -c '.redirect' <<< "$cur")
    if echo "$_YML_DATA" | jq -e 'has("redirect")' &>/dev/null; then
        local r_enabled r_to r_code r_keep
        r_enabled=$(echo "$_YML_DATA" | jq -r '.redirect.enabled')
        r_to=$(echo "$_YML_DATA" | jq -r '.redirect.to // empty')
        if [[ -z "$r_to" ]]; then
            want_redirect=null
        else
            r_code=$(echo "$_YML_DATA" | jq -r '.redirect.code')
            r_keep=$(echo "$_YML_DATA" | jq -r '.redirect.keep_path')
            if rule=$(_routes_build_app_redirect "$app" "$r_to" "$r_code" "$r_keep" 2>"$errf"); then
                want_redirect=$(jq -c --argjson e "$r_enabled" '.enabled = $e' <<< "$rule")
            else
                _YML_BLOCKERS+=("redirect: $(_yml_route_err)"); ok=false
            fi
        fi
    fi

    if echo "$_YML_DATA" | jq -e 'has("redirects")' &>/dev/null; then
        n=$(echo "$_YML_DATA" | jq '.redirects | length')
        for (( i = 0; i < n; i++ )); do
            local f t c k
            IFS=$'\t' read -r f t c k < <(echo "$_YML_DATA" | jq -r --argjson i "$i" '.redirects[$i] | [.from, .to, .code, .keep_path] | @tsv')
            if rule=$(_routes_build_redirect "$app" "$f" "$t" "$c" "$k" "$rules" 2>"$errf"); then
                want_redirects=$(jq -c --argjson r "$rule" '. + [$r]' <<< "$want_redirects")
            else
                _YML_BLOCKERS+=("redirects[${i}] ${f}: $(_yml_route_err)"); ok=false
            fi
        done
    else
        want_redirects=$(jq -c '.redirects' <<< "$cur")
    fi

    if echo "$_YML_DATA" | jq -e 'has("proxies")' &>/dev/null; then
        n=$(echo "$_YML_DATA" | jq '.proxies | length')
        for (( i = 0; i < n; i++ )); do
            local pp pu ps ph pt pb
            IFS=$'\t' read -r pp pu ps ph pt pb < <(echo "$_YML_DATA" | jq -r --argjson i "$i" \
                '.proxies[$i] | [.prefix, .upstream, .strip_prefix, .preserve_host, .timeout, .buffering] | @tsv')
            if rule=$(_routes_build_proxy "$app" "$pp" "$pu" "$ps" "$ph" "$pt" "$pb" yml "$rules" 2>"$errf"); then
                want_proxies=$(jq -c --argjson r "$rule" '. + [$r]' <<< "$want_proxies")
            else
                _YML_BLOCKERS+=("proxies[${i}] ${pp}: $(_yml_route_err)"); ok=false
            fi
        done
    else
        want_proxies=$(jq -c '.proxies' <<< "$cur")
    fi
    rm -f "$errf"
    unset -f _yml_route_err
    [[ "$ok" == true ]] || return 0

    local want
    want=$(jq -nc --argjson r "$want_redirect" --argjson rs "$want_redirects" --argjson ps "$want_proxies" \
        '{redirect: $r, redirects: ($rs | sort_by(.from)), proxies: ($ps | sort_by(.prefix))}')
    [[ "$(jq -S -c . <<< "$want")" == "$(jq -S -c . <<< "$cur")" ]] && return 0
    _YML_ROUTES_WANT="$want"

    # One action (one vhost regeneration, one nginx -t, one revert point) with
    # a readable summary of what differs.
    local parts=() added removed changed
    if [[ "$(jq -S -c '.redirect' <<< "$want")" != "$(jq -S -c '.redirect' <<< "$cur")" ]]; then
        if [[ "$(jq -r '.redirect' <<< "$want")" == "null" ]]; then
            parts+=("remove the app redirect")
        elif [[ "$(jq -r '.redirect.enabled' <<< "$want")" == "false" ]]; then
            parts+=("app redirect saved but off ($(jq -r '.redirect.to' <<< "$want"))")
        else
            parts+=("app redirect → $(jq -r '.redirect | "\(.to) (\(.code))"' <<< "$want")")
        fi
    fi
    local kind key
    for kind in redirects proxies; do
        key=from; [[ "$kind" == proxies ]] && key=prefix
        read -r added removed changed < <(jq -r --arg k "$kind" --arg key "$key" --argjson c "$cur" '
            (.[$k] | map({key: .[$key], value: .}) | from_entries) as $w
            | ($c[$k] | map({key: .[$key], value: .}) | from_entries) as $o
            | [ ($w | keys - ($o | keys) | length),
                ($o | keys - ($w | keys) | length),
                ([$w | keys[] | select($o[.] != null and $o[.] != $w[.])] | length) ] | @tsv' <<< "$want")
        (( added + removed + changed > 0 )) || continue
        local desc="${kind}:"
        (( added ))   && desc+=" +${added}"
        (( removed )) && desc+=" -${removed}"
        (( changed )) && desc+=" ~${changed}"
        parts+=("$desc")
    done
    local joined; joined=$(printf '%s, ' "${parts[@]}"); joined="${joined%, }"
    _YML_ACTIONS+=("routes||nginx routes — ${joined}")
}

_yml_print_plan() {
    echo -e "\n${BOLD}Plan for '${_YML_APP}'${NC} ${DIM}(${_YML_FILE})${NC}\n"
    if [[ ${#_YML_BLOCKERS[@]} -gt 0 ]]; then
        echo -e "  ${RED}${BOLD}Blocked${NC}"
        local b
        for b in "${_YML_BLOCKERS[@]}"; do echo -e "    ${RED}✗${NC} ${b}"; done
        echo ""
    fi
    if [[ ${#_YML_NOTES[@]} -gt 0 ]]; then
        echo -e "  ${BOLD}After deploy${NC}"
        local n
        for n in "${_YML_NOTES[@]}"; do echo -e "    ${DIM}•${NC} ${n}"; done
        echo ""
    fi
    if [[ ${#_YML_ACTIONS[@]} -eq 0 ]]; then
        if [[ ${#_YML_BLOCKERS[@]} -eq 0 ]]; then
            echo -e "  ${GREEN}Nothing to do — the server already matches cipi.yml.${NC}\n"
        fi
        return 0
    fi
    echo -e "  ${BOLD}Would change${NC}"
    local a desc
    for a in "${_YML_ACTIONS[@]}"; do
        desc="${a##*|}"
        echo -e "    ${CYAN}→${NC} ${desc}"
    done
    echo ""
}

# Load the libraries a plan or an apply needs. Each is loaded at most once:
# several of them declare readonly constants, and re-sourcing one mid-run would
# abort the command under `set -e`.
_yml_source_libs() {
    # shellcheck source=/dev/null
    declare -f db_create_database   >/dev/null 2>&1 || source "${CIPI_LIB}/db.sh"
    # shellcheck source=/dev/null
    declare -f _bk_profile_save     >/dev/null 2>&1 || source "${CIPI_LIB}/backup.sh"
    # routes.sh brings app.sh with it (www pair, basic auth, vhost rendering).
    # shellcheck source=/dev/null
    declare -f _routes_build_proxy  >/dev/null 2>&1 || source "${CIPI_LIB}/routes.sh"
    # shellcheck source=/dev/null
    declare -f _search_enable       >/dev/null 2>&1 || source "${CIPI_LIB}/search.sh"
    [[ "${1:-}" == "--with-app" ]] || return 0
    # shellcheck source=/dev/null
    declare -f _create_fpm_pool     >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
    # shellcheck source=/dev/null
    declare -f _horizon_enable      >/dev/null 2>&1 || source "${CIPI_LIB}/worker.sh"
    # shellcheck source=/dev/null
    declare -f _ini_set             >/dev/null 2>&1 || source "${CIPI_LIB}/ini.sh"
    # shellcheck source=/dev/null
    declare -f _health_set          >/dev/null 2>&1 || source "${CIPI_LIB}/health.sh"
    # shellcheck source=/dev/null
    declare -f _ssl_force           >/dev/null 2>&1 || source "${CIPI_LIB}/ssl.sh"
}

_yml_plan_cmd() {
    local app="${1:-}"; shift||true
    parse_args "$@"
    if [[ "${ARG_json:-}" == "true" ]]; then
        _yml_plan_json "$app"
        return
    fi
    _yml_resolve "$app"
    _yml_source_libs
    _yml_load || exit 1
    _yml_build_plan
    _yml_print_plan
    [[ ${#_YML_BLOCKERS[@]} -gt 0 ]] && return 1
    return 0
}

# Lines on stdin → a JSON array of strings (an empty input is []).
_yml_json_lines() {
    jq -Rsc 'split("\n") | map(select(length > 0))'
}

# cipi yml plan <app> --json — the whole picture in one object, for the panel
# API: whether a file is there, whether auto-apply is on, and what applying
# would change. A missing, invalid or blocked file is still a plan (exit 0);
# only an unknown app is an error.
#   {"app","file","auto","valid","in_sync","errors","warnings","changes":[{kind,summary}],"blockers","notes"}
# valid and in_sync are null when there is no file.
_yml_plan_json() {
    local app="$1" auto=false result errors="[]" warnings="[]" valid=null in_sync=null
    local changes="[]" blockers="[]" notes="[]"
    [[ -n "$app" ]] || { error "Usage: cipi yml plan <app> --json"; exit 1; }
    app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    _yml_file_arg_allowed
    [[ "$(app_get "$app" yml_auto)" == "true" ]] && auto=true
    _YML_APP="$app"
    _YML_FILE="${ARG_file:-}"
    [[ -n "$_YML_FILE" ]] || _YML_FILE=$(_yml_find_file "$app") || _YML_FILE=""

    if [[ -n "$_YML_FILE" ]]; then
        result=$(_yml_parse "$_YML_FILE" "$app") || true
        jq -e . <<< "$result" >/dev/null 2>&1 \
            || result='{"ok":false,"errors":["cipi.yml could not be read"],"warnings":[]}'
        warnings=$(jq -c '.warnings // []' <<< "$result")
        if [[ "$(jq -r '.ok' <<< "$result")" == "true" ]]; then
            valid=true
            _YML_DATA=$(jq '.data' <<< "$result")
            # The plan's helpers talk on stdout; only the JSON below may.
            _yml_source_libs >&2
            _yml_build_plan >&2
            local a
            changes=$(for a in "${_YML_ACTIONS[@]}"; do printf '%s\t%s\n' "${a%%|*}" "${a##*|}"; done \
                | jq -Rsc 'split("\n") | map(select(length > 0) | split("\t") | {kind: .[0], summary: .[1]})')
            blockers=$(printf '%s\n' "${_YML_BLOCKERS[@]}" | _yml_json_lines)
            notes=$(printf '%s\n' "${_YML_NOTES[@]}" | _yml_json_lines)
            in_sync=false
            [[ ${#_YML_ACTIONS[@]} -eq 0 && ${#_YML_BLOCKERS[@]} -eq 0 ]] && in_sync=true
        else
            valid=false
            errors=$(jq -c '.errors // []' <<< "$result")
        fi
    fi

    jq -nc --arg app "$app" --arg file "$_YML_FILE" --arg env "$(_yml_env_label "$app")" --argjson auto "$auto" \
        --argjson valid "$valid" --argjson in_sync "$in_sync" \
        --argjson errors "$errors" --argjson warnings "$warnings" \
        --argjson changes "$changes" --argjson blockers "$blockers" --argjson notes "$notes" \
        '{app: $app, env: $env, file: (if $file == "" then null else $file end), auto: $auto,
          valid: $valid, in_sync: $in_sync, errors: $errors, warnings: $warnings,
          changes: $changes, blockers: $blockers, notes: $notes}'
}

# Is this URL served by the app itself?
#
# The healthcheck URL is fetched by the server every five minutes and after
# every deploy, and the resulting status code comes back in alert emails. Left
# unrestricted, a project file could point it at anything reachable from the
# server — an internal address, another tenant — and read the answer out of the
# notifications. Restricting it to the app's own primary domain and aliases is
# both the safe rule and the only one that makes sense for a healthcheck.
_yml_url_belongs_to_app() {
    local app="$1" url="$2" host allowed a
    [[ -n "$url" ]] || return 1
    host="${url#*://}"; host="${host%%/*}"; host="${host%%:*}"
    host=$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')
    [[ -n "$host" ]] || return 1

    allowed=$(app_get "$app" domain)$'\n'
    allowed="${allowed}$(vault_read apps.json | jq -r --arg a "$app" '(.[$a].aliases // [])[]' 2>/dev/null || true)"

    while IFS= read -r a; do
        [[ -n "$a" ]] || continue
        a=$(printf '%s' "$a" | tr '[:upper:]' '[:lower:]')
        [[ "$host" == "$a" ]] && return 0
        # A wildcard alias covers its subdomains, one level deep, as nginx does.
        if [[ "$a" == \*.* ]]; then
            local base="${a#\*.}"
            [[ "$host" == *."$base" ]] && return 0
            [[ "$host" == "$base" ]] && return 0
        fi
    done <<< "$allowed"
    return 1
}

# One stable line on stdout when --auto is driving the apply, so the deploy
# log (and the success mail) can say what happened without parsing colours.
# $1 = true|false (the --auto flag)  $2 = result token
_yml_auto_result() {
    [[ "$1" == "true" ]] || return 0
    echo "cipi.yml-result: $2"
}

# ── Apply ────────────────────────────────────────────────────

_yml_apply_cmd() {
    local app="${1:-}"; shift||true
    parse_args "$@"
    local auto="${ARG_auto:-}"

    # --auto is the unattended, post-deploy path. Both of its gates are checked
    # before anything else, so the answer never depends on whether a file
    # happens to be present:
    #   1. the app must have opted in (cipi yml auto <app> on);
    #   2. a release without a cipi.yml is simply nothing to reconcile — asked
    #      for explicitly, a missing file stays an error.
    if [[ "$auto" == "true" ]]; then
        [[ -z "$app" ]] && { error "Usage: cipi yml apply <app>"; exit 1; }
        app_exists "$app" || { error "App '${app}' not found"; exit 1; }
        if [[ "$(app_get "$app" yml_auto)" != "true" ]]; then
            error "Automatic cipi.yml apply is not enabled for '${app}'"
            error "Turn it on with: cipi yml auto ${app} on"
            _yml_auto_result true "disabled"
            exit 1
        fi
        if [[ -z "${ARG_file:-}" ]] && ! _yml_find_file "$app" >/dev/null; then
            info "No cipi.yml in the current release of '${app}' — nothing to reconcile"
            _yml_auto_result true "no-file"
            return 0
        fi
    fi

    _yml_resolve "$app"
    _yml_source_libs --with-app

    if ! _yml_load "$([[ "$auto" == "true" ]] && echo true || echo false)"; then
        [[ "$auto" == "true" ]] && cipi_notify \
            "Cipi cipi.yml invalid: ${_YML_APP} on $(hostname)" \
            "The cipi.yml shipped with the latest release of '${_YML_APP}' failed validation and was not applied.\n\nServer: $(hostname)\nFile: ${_YML_FILE}\nTime: $(notify_now)\n\nRun: cipi yml validate ${_YML_APP}" \
            yml_fail
        _yml_auto_result "$auto" "invalid"
        exit 1
    fi

    _yml_build_plan

    if [[ ${#_YML_BLOCKERS[@]} -gt 0 ]]; then
        _yml_print_plan
        error "Nothing was applied — resolve the blocking items above first."
        [[ "$auto" == "true" ]] && cipi_notify \
            "Cipi cipi.yml blocked: ${_YML_APP} on $(hostname)" \
            "cipi.yml for '${_YML_APP}' could not be applied.\n\nServer: $(hostname)\nBlocked by:\n$(printf '  - %s\n' "${_YML_BLOCKERS[@]}")\nTime: $(notify_now)" \
            yml_fail
        _yml_auto_result "$auto" "blocked"
        exit 1
    fi

    if [[ ${#_YML_ACTIONS[@]} -eq 0 ]]; then
        if [[ "$auto" == "true" ]]; then
            info "cipi.yml already matches — nothing to reconcile"
            _yml_auto_result true "unchanged"
        else
            success "Nothing to do — the server already matches cipi.yml"
        fi
        return 0
    fi

    if [[ "${ARG_yes:-}" != "true" ]]; then
        _yml_print_plan
        if [[ -t 0 ]]; then
            confirm "Apply these changes to '${_YML_APP}'?" || { info "Cancelled"; return 0; }
        else
            error "Refusing to apply without confirmation. Re-run with --yes."
            exit 1
        fi
    fi

    local applied=0 failed=0 a kind
    for a in "${_YML_ACTIONS[@]}"; do
        kind="${a%%|*}"
        if _yml_apply_action "$a"; then
            ((applied++)) || true
        else
            ((failed++)) || true
            error "  failed: ${a##*|}"
        fi
    done

    echo ""
    if [[ $failed -eq 0 ]]; then
        success "Applied ${applied} change(s) from cipi.yml"
        log_action "YML APPLY: ${_YML_APP} applied=${applied}"
        cipi_notify \
            "Cipi cipi.yml applied: ${_YML_APP} on $(hostname)" \
            "cipi.yml was applied.\n\nServer: $(hostname)\nApp: ${_YML_APP}\nFile: ${_YML_FILE}\nChanges: ${applied}\nTime: $(notify_now)" \
            yml_apply
        _yml_auto_result "$auto" "applied=${applied}"
        return 0
    fi
    error "Applied ${applied} change(s), ${failed} failed"
    log_action "YML APPLY: ${_YML_APP} applied=${applied} failed=${failed}"
    cipi_notify \
        "Cipi cipi.yml partially applied: ${_YML_APP} on $(hostname)" \
        "cipi.yml was applied with errors.\n\nServer: $(hostname)\nApp: ${_YML_APP}\nApplied: ${applied}\nFailed: ${failed}\nTime: $(notify_now)" \
        yml_fail
    _yml_auto_result "$auto" "failed=${failed} applied=${applied}"
    return 1
}

_yml_apply_action() {
    local spec="$1" app="$_YML_APP"
    local kind; kind="${spec%%|*}"
    local rest; rest="${spec#*|}"

    case "$kind" in
        php)
            local ver="${rest%%|*}"
            step "PHP → ${ver}"
            app_edit "$app" "--php=${ver}" >/dev/null
            ;;
        alias-add)
            local dom="${rest%%|*}"
            step "alias + ${dom}"
            alias_add "$app" "$dom" >/dev/null
            ;;
        alias-remove)
            local dom="${rest%%|*}"
            step "alias - ${dom}"
            alias_remove "$app" "$dom" >/dev/null
            ;;
        ini)
            local pair="${rest%%|*}"
            step "php.ini ${pair}"
            # In a subshell: _ini_set exits on a refused value, and that must
            # fail this action, not end the apply before the remaining ones.
            ( _ini_set "$pair" "--app=${app}" >/dev/null ) || return 1
            ;;
        ini-unset)
            local key="${rest%%|*}"
            step "php.ini unset ${key}"
            _ini_unset "$key" "--app=${app}" >/dev/null
            ;;
        db)
            local name="${rest%%|*}"; rest="${rest#*|}"
            local engine="${rest%%|*}"
            step "database ${name} (${engine})"
            _yml_create_database "$name" "$engine"
            ;;
        horizon)
            local mode="${rest%%|*}"
            step "horizon ${mode}"
            if [[ "$mode" == "on" ]]; then _horizon_enable "$app" >/dev/null
            else _horizon_disable "$app" >/dev/null; fi
            ;;
        reverb)
            local mode="${rest%%|*}"
            step "reverb ${mode}"
            # Not silenced: enabling prints the credentials it generated, the
            # ws:// vs wss:// it settled on, and whether Supervisor still needs
            # a restart to lift its open-file limit.
            if [[ "$mode" == "on" ]]; then _app_reverb_enable "$app"
            else _app_reverb_disable "$app"; fi
            ;;
        worker-add|worker-sync)
            local q procs tries timeout
            q="${rest%%|*}"; rest="${rest#*|}"
            procs="${rest%%|*}"; rest="${rest#*|}"
            tries="${rest%%|*}"; rest="${rest#*|}"
            timeout="${rest%%|*}"
            step "worker ${q} (${procs} process(es))"
            _supervisor_remove_program "$app" "${app}-worker-${q}"
            _create_supervisor_worker "$app" "$(app_get "$app" php)" "$q" "$procs" "$tries" "$timeout"
            reload_supervisor || true
            supervisorctl start "${app}-worker-${q}:*" &>/dev/null || true
            ;;
        worker-remove)
            local q="${rest%%|*}"
            step "worker remove ${q}"
            supervisorctl stop "${app}-worker-${q}:*" &>/dev/null || true
            _supervisor_remove_program "$app" "${app}-worker-${q}"
            reload_supervisor || true
            ;;
        schedule)
            local mode="${rest%%|*}"
            step "scheduler ${mode}"
            if [[ "$mode" == "true" ]]; then _schedule_set on "$app" >/dev/null
            else _schedule_set off "$app" >/dev/null; fi
            ;;
        health)
            local h_url h_expect h_grace h_pd h_rb
            h_url="${rest%%|*}";    rest="${rest#*|}"
            h_expect="${rest%%|*}"; rest="${rest#*|}"
            h_grace="${rest%%|*}";  rest="${rest#*|}"
            h_pd="${rest%%|*}";     rest="${rest#*|}"
            h_rb="${rest%%|*}"
            step "healthcheck ${h_url}"
            local -a hargs=( "--url=${h_url}" "--expect=${h_expect}" )
            [[ -n "$h_grace" ]] && hargs+=( "--grace=${h_grace}" )
            # Always pass the explicit form of both switches, so applying the
            # file converges on exactly what it declares rather than inheriting
            # whatever the app happened to have.
            if [[ "$h_pd" == "false" ]]; then hargs+=( "--no-postdeploy" ); else hargs+=( "--postdeploy" ); fi
            if [[ "$h_rb" == "true" ]]; then hargs+=( "--rollback-on-unhealthy" ); else hargs+=( "--no-rollback-on-unhealthy" ); fi
            declare -f _health_set >/dev/null 2>&1 || source "${CIPI_LIB}/health.sh"
            _health_set "$app" "${hargs[@]}" >/dev/null
            # _health_set only ever sets a grace; the file not naming one means none.
            [[ -n "$h_grace" ]] || app_unset "$app" health_grace
            ;;
        health-unset)
            step "healthcheck removed"
            declare -f _health_unset >/dev/null 2>&1 || source "${CIPI_LIB}/health.sh"
            _health_unset "$app" >/dev/null
            ;;
        www)
            local mode="${rest%%|*}"
            step "www ${mode}"
            case "$mode" in
                to-root)   www_force_to_root "$app" >/dev/null ;;
                from-root) www_force_from_root "$app" >/dev/null ;;
                none)      www_clear "$app" >/dev/null ;;
            esac
            ;;
        basicauth-user)
            local u="${rest%%|*}" h
            h=$(echo "$_YML_DATA" | jq -r --arg u "$u" '.app.basic_auth.users[] | select(.name == $u) | .password_hash // empty')
            [[ -n "$h" ]] || return 1
            step "basic auth user ${u}"
            _basicauth_write_hash "$app" "$u" "$h" || return 1
            log_action "BASICAUTH USER SET (cipi.yml): ${app} user=${u}"
            ;;
        basicauth-user-remove)
            local u="${rest%%|*}"
            step "basic auth user ${u} removed"
            _basicauth_remove_user "$app" "$u" || return 1
            log_action "BASICAUTH USER REMOVED (cipi.yml): ${app} user=${u}"
            ;;
        basicauth)
            local mode="${rest%%|*}"
            step "basic auth ${mode}"
            if [[ "$mode" == "on" ]]; then
                [[ -s "$(_basicauth_file "$app")" ]] || { error "no basic auth users on the server"; return 1; }
                app_set "$app" basic_auth "true"
                _create_nginx_vhost "$app" "$(app_get "$app" domain)" "$(app_get "$app" php)"
                _nginx_reapply_ssl "$app"
                log_action "BASICAUTH ENABLED (cipi.yml): ${app}"
                cipi_notify \
                    "Cipi basic auth enabled: ${app} on $(hostname)" \
                    "HTTP basic auth was enabled from cipi.yml.\n\nServer: $(hostname)\nApp: ${app}\nDomain: $(app_get "$app" domain)\nUsers: $(cut -d: -f1 "$(_basicauth_file "$app")" | paste -sd, -)\nTime: $(notify_now)" \
                    basicauth_enable
            else
                basicauth_disable "$app" >/dev/null
            fi
            ;;
        search)
            local mode="${rest%%|*}"
            step "search ${mode}"
            # Subshell: both exit on refusal, and one failed action must not end
            # the whole apply.
            if [[ "$mode" == "on" ]]; then ( _search_enable "$app" >/dev/null ) || return 1
            else ( _search_disable "$app" >/dev/null ) || return 1; fi
            info "  .env changed — a cached config keeps the old values until the next deploy or config:clear"
            ;;
        routes)
            step "nginx routes"
            _yml_apply_routes
            ;;
        serverless)
            # shellcheck source=/dev/null
            declare -f _sls_yml_apply >/dev/null 2>&1 || source "${CIPI_LIB}/serverless.sh"
            step "serverless ${rest%%:*}"
            # Subshell: the serverless commands exit on refusal, and one failed
            # action must not end the whole apply.
            ( _sls_yml_apply "$app" "${rest%%|*}" ) || return 1
            ;;
        aws-mail|aws-storage|aws-database|aws-cache|aws-queues)
            # shellcheck source=/dev/null
            declare -f _aws_yml_apply >/dev/null 2>&1 || source "${CIPI_LIB}/aws.sh"
            step "${kind} ${rest%%|*}"
            # Subshell: the aws commands exit on refusal, and one failed action
            # must not end the whole apply.
            ( _aws_yml_apply "$app" "$kind" "${rest%%|*}" ) || return 1
            ;;
        backup-init)
            step "backup: local copies only"
            _bk_init_local || return 1
            log_action "BACKUP INIT LOCAL (cipi.yml): ${app}"
            ;;
        backup-profile)
            local pname="${rest%%|*}"
            step "backup profile ${pname}"
            _yml_apply_backup_profile "$pname"
            ;;
        backup-profile-remove)
            local pname="${rest%%|*}"
            step "remove backup profile ${pname}"
            # Only a profile this file created, in the app's own namespace.
            [[ "$pname" == "$app" || "$pname" == "${app}-"* ]] || return 1
            _bk_profile_delete "$pname" || return 1
            app_set_json "$app" backup_profiles "$(vault_read apps.json \
                | jq -c --arg a "$app" --arg p "$pname" '(.[$a].backup_profiles // []) - [$p]')"
            log_action "BACKUP PROFILE REMOVE (cipi.yml): ${app} ${pname} (archives kept)"
            ;;
        backup-profile-forget)
            local pname="${rest%%|*}"
            [[ "$pname" == "$app" || "$pname" == "${app}-"* ]] || return 1
            step "drop ${pname} from the backup list"
            app_set_json "$app" backup_profiles "$(vault_read apps.json \
                | jq -c --arg a "$app" --arg p "$pname" '(.[$a].backup_profiles // []) - [$p]')"
            ;;
        deploy-branch)
            # The validator already refused anything validate_git_branch would;
            # checked again here because this is the step that writes.
            local nb_branch="${rest%%|*}"
            validate_git_branch "$nb_branch" || { error "  invalid branch name '${nb_branch}'"; return 1; }
            step "deploy branch → ${nb_branch}"
            app_branch_set "$app" "$nb_branch"
            log_action "BRANCH UPDATED (cipi.yml): ${app} → ${nb_branch}"
            ;;
        deploy-cfg)
            local pairs="${rest%%|*}" pair dk dv
            step "deploy config ${pairs//;/ }"
            local -a dc_list=()
            IFS=';' read -ra dc_list <<< "$pairs"
            for pair in "${dc_list[@]}"; do
                dk="${pair%%=*}"; dv="${pair#*=}"
                case "$dk" in
                    keep_releases) app_set "$app" keep_releases "$dv" ;;
                    build_timeout|step_timeout)
                        deploy_timeout_set "$app" "${dk%_timeout}" "$dv" || { error "  ${dk}: not a number of seconds Cipi takes (${dv})"; return 1; } ;;
                    migrate|optimize|storage_link|queue_restart|horizon_terminate)
                        if [[ "$dv" == "false" ]]; then app_set "$app" "deploy_${dk}" "false"
                        else app_unset "$app" "deploy_${dk}"; fi ;;
                    predeploy_snapshot)
                        if [[ "$dv" == "true" ]]; then app_set "$app" predeploy_snapshot "true"
                        else app_unset "$app" predeploy_snapshot; fi ;;
                    extra_artisan)
                        if [[ -z "$dv" ]]; then app_unset "$app" extra_artisan
                        else app_set_json "$app" extra_artisan "$(printf '%s' "$dv" | jq -R -c 'split(",")')"; fi ;;
                esac
            done
            _create_deployer_config_for_app "$app"
            log_action "DEPLOY-CONFIG UPDATED (cipi.yml): ${app} ${pairs}"
            ;;
        shared-dirs)
            # Same checks as cipi app edit --shared-dirs; the recipe reads the list at each deploy.
            local sdl; sdl=$(echo "$_YML_DATA" | jq -r '.deploy.shared_dirs // ""')
            sdl=$(shared_dirs_clean "$(shared_kind_of_app "$app")" "$sdl" "$(app_get "$app" docroot)") || return 1
            step "shared directories ${sdl:-(only what the type shares)}"
            if [[ -n "$sdl" ]]; then app_set "$app" shared_dirs "$sdl"; else app_unset "$app" shared_dirs; fi
            _deployer_shared_hook "$app"
            log_action "SHARED DIRS (cipi.yml): ${app} ${sdl:-none}"
            ;;
        node-build)
            # Same checks and the same script as cipi app deploy-config --node-build.
            local nb; nb=$(echo "$_YML_DATA" | jq -r '.deploy.node_build // ""')
            step "asset build ${nb:-(none)}"
            if [[ -z "$nb" ]]; then
                app_unset "$app" node_build
            else
                _validate_node_build_cmd "$nb" || { error "  invalid build command: ${nb}"; return 1; }
                app_set "$app" node_build "$nb"
            fi
            _sync_node_build_script "$app"
            log_action "NODE BUILD (cipi.yml): ${app} ${nb:-none}"
            ;;
        limits)
            local pairs="${rest%%|*}" pair lk lv
            step "app limits ${pairs//;/ }"
            unset ARG_fpm_max_children ARG_memory_limit ARG_octane_workers ARG_worker_procs ARG_request_timeout ARG_fpm_timeout ARG_force 2>/dev/null || true
            local -a lim_args=() lim_list=()
            IFS=';' read -ra lim_list <<< "$pairs"
            for pair in "${lim_list[@]}"; do
                lk="${pair%%=*}"; lv="${pair#*=}"
                lim_args+=("--${lk//_/-}=${lv}")
            done
            # Subshell: app_limits exits on a bad value, and one failed action
            # must not end the whole apply.
            ( app_limits "$app" "${lim_args[@]}" >/dev/null ) || return 1
            log_action "APP LIMITS (cipi.yml): ${app} ${pairs}"
            ;;
        sslforce)
            step "force HTTPS"
            declare -f _ssl_force >/dev/null 2>&1 || source "${CIPI_LIB}/ssl.sh"
            ( _ssl_force "$app" >/dev/null ) || return 1
            ;;
        crons)
            step "scheduled commands (crontab)"
            local cron_keep cron_want
            cron_keep=$(crontab -u "$app" -l 2>/dev/null | grep -v '# cipi-yml$' || true)
            # Built again now, not taken from the plan: a `php` action earlier
            # in this apply changed the version the lines carry.
            cron_want=$(_yml_crons_lines "$app")
            {
                [[ -n "$cron_keep" ]] && printf '%s\n' "$cron_keep"
                [[ -n "$cron_want" ]] && printf '%s\n' "$cron_want"
            } | crontab -u "$app" - || return 1
            app_set_json "$app" yml_crons "$(echo "$_YML_DATA" | jq -c '.crons')"
            log_action "YML CRONS: ${app} entries=$(echo "$_YML_DATA" | jq '.crons | length')"
            ;;
        *)
            error "Unknown plan action: ${kind}"
            return 1
            ;;
    esac
}

_yml_apply_routes() {
    local app="$_YML_APP" want="$_YML_ROUTES_WANT"
    [[ -n "$want" ]] || return 0
    _routes_preflight || return 1

    local before; before=$(_routes_app_json "$app")
    local cur_rd cur_px
    cur_rd=$(jq -S -c '{r: (.redirect // null), rs: ((.redirects // []) | sort_by(.from))}' <<< "$before")
    cur_px=$(jq -S -c '(.proxies // []) | sort_by(.prefix)' <<< "$before")

    if [[ "$(jq -r '.redirect' <<< "$want")" == "null" ]]; then
        app_unset "$app" redirect
    else
        app_set_json "$app" redirect "$(jq -c '.redirect' <<< "$want")"
    fi
    app_set_json "$app" redirects "$(jq -c '.redirects' <<< "$want")"
    app_set_json "$app" proxies "$(jq -c '.proxies' <<< "$want")"
    _routes_apply "$app" "$before" || return 1

    local summary
    summary=$(jq -r '"app redirect: \(if .redirect == null then "none" elif .redirect.enabled then "\(.redirect.to) (\(.redirect.code))" else "off" end), path redirects: \(.redirects | length), proxies: \(.proxies | length)"' <<< "$want")
    if [[ "$(jq -S -c '{r: .redirect, rs: .redirects}' <<< "$want")" != "$cur_rd" ]]; then
        _routes_notify redirect_change "$app" "REDIRECTS FROM CIPI.YML: ${app} — ${summary}"
    fi
    if [[ "$(jq -S -c '.proxies' <<< "$want")" != "$cur_px" ]]; then
        _routes_notify proxy_change "$app" "PROXIES FROM CIPI.YML: ${app} — ${summary}"
    fi
    return 0
}

# Create a declared database and hand its credentials to the app rather than
# printing them: the .env in shared/ is where the app will look for them.
_yml_create_database() {
    local name="$1" engine="$2" app="$_YML_APP"
    local pass; pass=$(generate_password 40)
    db_create_database "$engine" "$name" "$name" "$pass" || return 1
    _db_meta_set "$engine" "$name" "$name"
    log_action "YML DB CREATED: ${name} (${engine}) for ${app}"

    # Credentials go to a root-readable file next to the app's .env; writing
    # them into .env itself would guess at variable names the app may not use.
    local out="/home/${app}/shared/cipi-databases.env"
    if [[ -d "/home/${app}/shared" ]]; then
        local upper; upper=$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')
        # Written as the app user (app_as in common.sh). Root ran touch, chown
        # and chmod on this path: as a symlink it gave the app any file.
        local prev=""
        prev=$(app_read "$app" "$out") || prev=""
        {
            [[ -n "$prev" ]] && { grep -v "^${upper}_DB_" <<< "$prev" || true; }
            printf '%s_DB_CONNECTION=%s\n' "$upper" "$(db_engine_laravel_connection "$engine")"
            printf '%s_DB_HOST=127.0.0.1\n' "$upper"
            printf '%s_DB_PORT=%s\n' "$upper" "$(db_engine_port "$engine")"
            printf '%s_DB_DATABASE=%s\n' "$upper" "$name"
            printf '%s_DB_USERNAME=%s\n' "$upper" "$name"
            printf '%s_DB_PASSWORD=%s\n' "$upper" "$pass"
        } | app_write "$app" "$out" 600 \
            && info "  credentials written to ${out}" \
            || warn "  could not write ${out} — credentials: user=${name} password=${pass}"
    else
        warn "  no shared/ directory — credentials: user=${name} password=${pass}"
    fi
    cipi_notify \
        "Cipi database created: ${name} (${engine}) on $(hostname)" \
        "A database declared in cipi.yml was created.\n\nServer: $(hostname)\nApp: ${app}\nEngine: ${engine}\nDatabase: ${name}\nTime: $(notify_now)" \
        db_create
    return 0
}

# The profile JSON the file asks for, built on what the server stores (a
# declared key wins, the rest stays). Pure: nothing is written. The plan
# compares it with the stored profile — until 5.8.2 every declared profile
# that existed was an "update" on every plan — and apply saves it.
_yml_backup_profile_desired() {
    local pname="$1"
    local spec; spec=$(echo "$_YML_DATA" | jq -c --arg n "$pname" '.backup.profiles[] | select(.name == $n)')
    [[ -z "$spec" ]] && return 1

    local base
    if _bk_profile_exists "$pname"; then
        base=$(_bk_profile_json "$pname")
    else
        base=$(_bk_default_profile_json)
    fi

    # A new profile that does not say where it writes goes where it can:
    # S3 when a bucket is configured, this server otherwise.
    if ! _bk_profile_exists "$pname" && ! echo "$spec" | jq -e 'has("destinations")' &>/dev/null; then
        if _bk_has_s3; then
            base=$(echo "$base" | jq '.destinations = ["s3"]')
        else
            base=$(echo "$base" | jq '.destinations = ["local"]')
        fi
    fi

    local json="$base"
    json=$(echo "$json" | jq --argjson s "$spec" '
        .scope        = ($s.scope // .scope)
        | .databases  = ($s.databases // .databases)
        | .exclude_databases = ($s.exclude_databases // .exclude_databases)
        | .exclude_tables    = ($s.exclude_tables // .exclude_tables)
        | .exclude_paths     = ($s.exclude_paths // .exclude_paths // [])
        | .destinations      = ($s.destinations // .destinations)
        | .encrypt           = (if ($s | has("encrypt")) then $s.encrypt else .encrypt end)
        | .retention         = ($s.retention // .retention)
        | .enabled           = true
    ')

    # Schedule: "every" is translated here so the stored profile always carries
    # both the cron line and the interval the staleness check needs.
    local every cron
    every=$(echo "$spec" | jq -r '.every // empty')
    cron=$(echo "$spec" | jq -r '.cron // empty')
    if [[ -n "$every" ]]; then
        local es; es=$(_bk_every_to_cron "$every") || return 1
        json=$(echo "$json" | jq --arg c "${es#*$'\t'}" --argjson i "${es%%$'\t'*}" \
            '.cron = $c | .interval_seconds = $i')
    elif [[ -n "$cron" ]]; then
        _bk_valid_cron "$cron" || return 1
        json=$(echo "$json" | jq --arg c "$cron" --argjson i "$(_bk_cron_interval_seconds "$cron")" \
            '.cron = $c | .interval_seconds = $i')
    fi

    printf '%s\n' "$json"
}

_yml_apply_backup_profile() {
    local pname="$1" json
    json=$(_yml_backup_profile_desired "$pname") || return 1

    if [[ "$(echo "$json" | jq -r '.encrypt')" == "true" ]]; then
        _bk_key_ensure || return 1
    fi

    _bk_profile_save "$pname" "$json"

    # Remember which profiles this file created, so they are removed with the
    # app — or by a later apply that no longer declares them. Names whose
    # profile is already gone (removed by hand) are dropped on the way.
    local owned n kept="[]"
    owned=$(vault_read apps.json | jq -c --arg a "$_YML_APP" --arg p "$pname" '(.[$a].backup_profiles // []) + [$p] | unique')
    while IFS= read -r n; do
        [[ -n "$n" ]] || continue
        _bk_profile_exists "$n" && kept=$(jq -c --arg n "$n" '. + [$n]' <<< "$kept")
    done < <(jq -r '.[]' <<< "$owned")
    app_set_json "$_YML_APP" backup_profiles "$kept"
    return 0
}

# ── Post-deploy steps (deploy.post) ──────────────────────────
#
# Runs allowlisted commands from cipi.yml after a release goes live. Unlike
# `apply`, this is not server reconciliation — it executes every time the file
# declares steps, on both `cipi deploy` and the webhook path.

# One `local` per name that reads another: bash expands every word of a
# `local` before it assigns any of them, so `home="/home/${app}" wd="$home"` on
# one line read the caller's `app` and `home` (#611).
_yml_post_deploy_workdir() {
    local app="$1"
    local home="/home/${app}"
    local wd="$home"
    if [[ -d "${home}/current" ]]; then
        wd="${home}/current"
    elif [[ -d "${home}/htdocs" ]]; then
        wd="${home}/htdocs"
        # A release of the app's own Deployer: its cipi.yml, its folder.
        case "$(_yml_find_file "$app" || true)" in "${home}/htdocs/current/"*) wd="${home}/htdocs/current" ;; esac
    fi
    echo "$wd"
}

_yml_post_deploy_is_custom() {
    local app="$1"
    local home="/home/${app}"
    [[ ! -f "${home}/current/artisan" && -d "${home}/htdocs" ]]
}

# Run one validated step. $1=as (root|self) $2=app $3=php_ver $4=run $5+=argv
_yml_post_deploy_exec() {
    local as="$1" app="$2" php_ver="$3" run="$4"; shift 4
    local -a argv=("$@") wd cmd_q args_q
    wd=$(_yml_post_deploy_workdir "$app")
    local -a env=(CI=true DEBIAN_FRONTEND=noninteractive GIT_TERMINAL_PROMPT=0 GIT_PAGER=cat PAGER=cat COMPOSER_NO_INTERACTION=1 NPM_CONFIG_YES=true)
    # Node apps build with their own Node major (lib/node.sh). ~/.deployer/node.json
    # names it and is readable by root and by the app user alike.
    local node_major
    # Root reads it as the app user (app_as in common.sh); the app user, in
    # cipi-app-post-deploy — which loads this file alone — reads it directly.
    if [[ "${EUID:-$(id -u)}" -eq 0 ]] && declare -f app_read >/dev/null 2>&1; then
        node_major=$(app_read "$app" "/home/${app}/.deployer/node.json" | jq -r '.version // empty' 2>/dev/null || true)
    else
        node_major=$(jq -r '.version // empty' "/home/${app}/.deployer/node.json" 2>/dev/null || true)
    fi
    if [[ "$node_major" =~ ^[0-9]{2}$ && -d "/opt/cipi/node/${node_major}/bin" ]]; then
        env+=("PATH=/opt/cipi/node/${node_major}/bin:/usr/local/bin:/usr/bin:/bin")
    else
        # Cron's PATH has no /usr/local/bin, where the server default lives.
        env+=("PATH=/usr/local/bin:/usr/bin:/bin")
    fi

    case "$run" in
        artisan)
            if _yml_post_deploy_is_custom "$app"; then
                warn "  skip artisan (custom app)"
                return 0
            fi
            [[ -f "${wd}/artisan" ]] || { error "  artisan not found in ${wd}"; return 1; }
            cmd_q=$(printf '%q' "/usr/bin/php${php_ver}")
            args_q=" artisan"
            local a
            for a in "${argv[@]}"; do args_q+=" $(printf '%q' "$a")"; done
            ;;
        npm|npx|yarn|pnpm|composer|php|node)
            cmd_q=$(printf '%q' "$run")
            args_q=""
            for a in "${argv[@]}"; do args_q+=" $(printf '%q' "$a")"; done
            ;;
        *)
            error "  unknown runner: ${run}"
            return 1
            ;;
    esac

    local inner="cd $(printf '%q' "$wd") && exec ${cmd_q}${args_q}"
    if [[ "$as" == "self" ]]; then
        env "${env[@]}" bash -c "$inner"
    else
        sudo -u "$app" env "${env[@]}" bash -c "$inner"
    fi
}

# Echo a one-line summary on stdout; return the step runner's exit code.
# $1=app $2=php_ver $3=log_file (optional) $4=quiet (true for --auto webhook)
# $5=as (root|self — who invokes the runners; default root)
_yml_post_deploy_run() {
    local app="$1" php_ver="$2" lf="${3:-}" quiet="${4:-false}" as="${5:-root}"
    local file result steps n on_fail i run line rc=0 failed=0 step_rc
    local -a argv=()

    file=$(_yml_find_file "$app") || { echo "none declared"; return 0; }

    result=$(_yml_parse "$file" "$app") || { echo "invalid cipi.yml"; return 1; }
    [[ "$(echo "$result" | jq -r '.ok')" == "true" ]] || { echo "invalid cipi.yml"; return 1; }

    steps=$(echo "$result" | jq -c '.data.deploy.post // []')
    n=$(echo "$steps" | jq 'length')
    [[ "$n" -gt 0 ]] || { echo "none declared"; return 0; }

    on_fail=$(echo "$result" | jq -r '.data.deploy.post_on_failure // "warn"')

    # The deploy log only: stdout is the summary line the callers capture, and
    # the terminal gets one `step` line per step on stderr below.
    _yml_post_deploy_log() {
        [[ -n "$lf" ]] && printf '[%(%Y-%m-%d %H:%M:%S)T] %s\n' -1 "$1" >> "$lf" 2>/dev/null || true
        return 0
    }

    _yml_post_deploy_log "===== post-deploy steps (${n}, post_on_failure=${on_fail}) ====="

    for ((i=0; i<n; i++)); do
        run=$(echo "$steps" | jq -r ".[$i].run")
        mapfile -t argv < <(echo "$steps" | jq -r ".[$i].argv[]?")
        line="${run} ${argv[*]}"
        [[ "$quiet" != "true" ]] && step "Post-deploy [$((i+1))/${n}]: ${line}" >&2
        _yml_post_deploy_log "post-deploy [$((i+1))/${n}]: ${line}"

        step_rc=0
        _yml_post_deploy_exec "$as" "$app" "$php_ver" "$run" "${argv[@]}" >>"${lf:-/dev/null}" 2>&1 || step_rc=$?
        if [[ $step_rc -ne 0 ]]; then
            ((failed++)) || true
            _yml_post_deploy_log "post-deploy FAILED (${step_rc}): ${line}"
            [[ "$quiet" != "true" ]] && error "  failed (exit ${step_rc}): ${line}"
            if [[ "$on_fail" == "abort" ]]; then
                cipi_notify \
                    "Cipi post-deploy failed: ${app} on $(hostname)" \
                    "A post-deploy step declared in cipi.yml failed and post_on_failure is 'abort'.\n\nServer: $(hostname)\nApp: ${app}\nStep: ${line}\nExit: ${step_rc}\nTime: $(notify_now)\n\nDeploy log: ${lf:-/home/${app}/logs/deploy.log}" \
                    yml_post_fail 2>/dev/null || true
                echo "${failed} of ${n} failed (abort)"
                return "$step_rc"
            fi
            rc=1
        else
            _yml_post_deploy_log "post-deploy OK: ${line}"
        fi
    done

    if [[ $failed -eq 0 ]]; then
        echo "${n} step(s) OK"
        return 0
    fi
    cipi_notify \
        "Cipi post-deploy failed: ${app} on $(hostname)" \
        "One or more post-deploy steps declared in cipi.yml failed (post_on_failure: warn — deploy left live).\n\nServer: $(hostname)\nApp: ${app}\nFailed: ${failed} of ${n}\nTime: $(notify_now)\n\nDeploy log: ${lf:-/home/${app}/logs/deploy.log}" \
        yml_post_fail 2>/dev/null || true
    echo "${failed} of ${n} failed (warn)"
    return "$rc"
}

_yml_post_deploy_cmd() {
    local app="${1:-}"; shift||true
    parse_args "$@"
    local auto="${ARG_auto:-}" quiet="false"
    [[ "$auto" == "true" ]] && quiet="true"
    [[ -z "$app" ]] && { error "Usage: cipi yml post-deploy <app> [--auto]"; exit 1; }
    app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    local php_ver; php_ver=$(app_get "$app" php)
    [[ -n "$php_ver" ]] || { error "App '${app}' has no PHP version configured"; exit 1; }
    local lf="/var/log/cipi-apps/${app}/deploy.log"
    declare -f app_log_dir_ensure >/dev/null 2>&1 && { app_log_dir_ensure "$app" || true; }
    local summary rc=0
    summary=$(_yml_post_deploy_run "$app" "$php_ver" "$lf" "$quiet") || rc=$?
    [[ "$quiet" == "true" ]] || success "Post-deploy: ${summary}"
    return "$rc"
}

# ── Automatic apply after deploy ─────────────────────────────

# The deploy trigger runs as the app user, so applying after a deploy needs
# exactly one narrowly scoped sudo rule — that command line and no other.
# Written (or removed) from apps.json's yml_auto, so the flag and the rule never
# disagree: `cipi yml auto`, `cipi sync import|update` and migration 5.6.4 all
# go through here. Returns 1 when the rule was rejected and is not in place.
yml_auto_sudoers_sync() {
    local app="$1" sudoers="/etc/sudoers.d/cipi-${1}-yml" tmp
    if [[ "$(app_get "$app" yml_auto)" != "true" ]]; then
        rm -f "$sudoers"
        return 0
    fi
    # Checked before it goes live, then moved into place: sudo skips names with
    # a dot, so it never reads a half-written or rejected rule.
    tmp="${sudoers}.tmp.$$"
    cat > "$tmp" <<SUDO
${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi yml apply ${app} --yes --auto
${app} ALL=(root) NOPASSWD: /usr/local/bin/cipi yml node-sync ${app} *
SUDO
    chmod 440 "$tmp"
    if command -v visudo >/dev/null 2>&1 && ! visudo -cf "$tmp" &>/dev/null; then
        rm -f "$tmp" "$sudoers"
        return 1
    fi
    mv -f "$tmp" "$sudoers"
}

_yml_auto_cmd() {
    local app="${1:-}" mode="${2:-status}"
    shift 2 2>/dev/null || true
    # `cipi yml auto <app> --json` is the status, like `cipi yml auto <app>`.
    [[ "$mode" == --* ]] && { set -- "$mode" "$@"; mode="status"; }
    parse_args "$@"
    [[ -z "$app" ]] && { error "Usage: cipi yml auto <app> on|off|status [--json]"; exit 1; }
    app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    local sudoers="/etc/sudoers.d/cipi-${app}-yml"

    case "$mode" in
        on|enable)
            app_set "$app" yml_auto "true"
            if ! yml_auto_sudoers_sync "$app"; then
                app_unset "$app" yml_auto
                error "sudoers rule rejected — automatic apply not enabled"
                exit 1
            fi
            success "cipi.yml will be applied after every successful deploy of '${app}'"
            info "Both paths: 'cipi deploy ${app}' and the Git webhook."
            warn "Anyone who can commit to the repository can now change this app's"
            warn "aliases, PHP settings, limits, workers, deploy recipe, scheduled"
            warn "commands, databases and backup schedule."
            [[ "$(app_get "$app" runtime)" == "node" ]] \
                && warn "For this Node app also: node mode, Node version, build and start commands — read by each deploy before the build."
            log_action "YML AUTO ON: $app"
            ;;
        off|disable)
            app_unset "$app" yml_auto
            yml_auto_sudoers_sync "$app"
            success "Automatic cipi.yml apply disabled for '${app}'"
            log_action "YML AUTO OFF: $app"
            ;;
        status)
            local f
            if [[ "${ARG_json:-}" == "true" ]]; then
                f=$(_yml_find_file "$app") || f=""
                jq -nc --arg app "$app" --arg file "$f" --arg env "$(_yml_env_label "$app")" \
                    --argjson auto "$([[ "$(app_get "$app" yml_auto)" == "true" ]] && echo true || echo false)" \
                    --argjson rule "$([[ -f "$sudoers" ]] && echo true || echo false)" \
                    '{app: $app, env: $env, auto: $auto, sudoers: $rule, file: (if $file == "" then null else $file end)}'
                return 0
            fi
            local yenv; yenv=$(_yml_env_label "$app")
            echo -e "\n${BOLD}cipi.yml for '${app}'${NC}"
            printf "  %-16s %s ${DIM}%s${NC}\n" "Environment" "$yenv" "— reads cipi-${yenv}.yml first, then cipi.yml (cipi app edit ${app} --env=…)"
            if f=$(_yml_find_file "$app"); then
                printf "  %-16s %s\n" "File" "$f"
            else
                printf "  %-16s ${DIM}%s${NC}\n" "File" "not present in the current release"
            fi
            if [[ "$(app_get "$app" yml_auto)" == "true" ]]; then
                printf "  %-16s ${GREEN}%s${NC}\n" "Auto-apply" "on — after every successful deploy (CLI and webhook)"
                [[ -f "$sudoers" ]] \
                    || printf "  %-16s ${YELLOW}%s${NC}\n" "" "sudoers rule missing — webhook deploys skip it; run: cipi yml auto ${app} on"
            else
                printf "  %-16s ${DIM}%s${NC}\n" "Auto-apply" "off — deploys ignore the file"
                printf "  %-16s ${DIM}%s${NC}\n" "" "apply by hand: cipi yml apply ${app}"
                printf "  %-16s ${DIM}%s${NC}\n" "" "or turn it on:  cipi yml auto ${app} on"
            fi
            echo ""
            ;;
        *) error "Use: cipi yml auto <app> on|off|status"; exit 1 ;;
    esac
}

# ── Generate ─────────────────────────────────────────────────
#
# Print the cipi.yml that describes an app as it is configured *right now*, so
# it can be pasted into the repository instead of written from scratch. This is
# the reverse of `apply`: read the live server, emit the declaration. Running
# `cipi yml plan` against freshly generated output should report no changes.

# Emit a YAML scalar, quoting whenever a plain one would be misread — a leading
# "*" is an alias, "8.5" is a float, "on"/"off"/"no" are booleans.
_yml_q() {
    local v="$1" lower
    if [[ -z "$v" ]]; then echo '""'; return; fi
    lower=$(printf '%s' "$v" | tr '[:upper:]' '[:lower:]')
    case "$lower" in
        true|false|on|off|yes|no|null|~) printf '"%s"\n' "$v"; return ;;
    esac
    if [[ "$v" =~ ^[A-Za-z][A-Za-z0-9._/-]*$ ]]; then
        printf '%s\n' "$v"
        return
    fi
    printf '"%s"\n' "${v//\"/\\\"}"
}

# "a,b" → [ "a", "b" ] on one line.
_yml_flow() {
    local out="" item
    for item in "$@"; do
        [[ -n "$item" ]] || continue
        out="${out}${out:+, }$(_yml_q "$item")"
    done
    printf '[%s]\n' "$out"
}

# Turn a stored cron expression back into the friendlier `every:` form when it
# maps cleanly onto one; otherwise the caller keeps the cron line.
_yml_cron_to_every() {
    local expr="$1" min hour dom mon dow
    read -r min hour dom mon dow <<< "$expr"
    [[ "$mon" == "*" && "$dow" == "*" ]] || return 1
    if [[ "$min" =~ ^\*/([0-9]+)$ && "$hour" == "*" && "$dom" == "*" ]]; then
        echo "${BASH_REMATCH[1]}m"; return 0
    fi
    if [[ "$min" == "0" && "$hour" =~ ^\*/([0-9]+)$ && "$dom" == "*" ]]; then
        echo "${BASH_REMATCH[1]}h"; return 0
    fi
    if [[ "$min" == "0" && "$hour" == "2" && "$dom" == "*" ]]; then
        echo "1d"; return 0
    fi
    if [[ "$min" == "0" && "$hour" == "2" && "$dom" =~ ^\*/([0-9]+)$ ]]; then
        echo "${BASH_REMATCH[1]}d"; return 0
    fi
    return 1
}

# Queue workers as "<queue>\t<procs>\t<tries>\t<timeout>", read back out of the
# supervisor program Cipi wrote for them.
_yml_read_workers() {
    local app="$1"
    local conf="/etc/supervisor/conf.d/${app}.conf"
    [[ -f "$conf" ]] || return 0
    awk -v app="$app" '
        $0 ~ "^\\[program:" app "-worker-" {
            if (queue != "") print queue "\t" procs "\t" tries "\t" timeout
            queue = $0
            sub("^\\[program:" app "-worker-", "", queue)
            sub("\\]$", "", queue)
            procs = 1; tries = 3; timeout = 3600
            next
        }
        /^\[program:/ {
            if (queue != "") print queue "\t" procs "\t" tries "\t" timeout
            queue = ""
            next
        }
        queue != "" && /^numprocs=/ { procs = substr($0, 10) }
        queue != "" && /--tries=/ {
            t = $0; sub(/.*--tries=/, "", t); sub(/[^0-9].*/, "", t); if (t != "") tries = t
        }
        queue != "" && /--max-time=/ {
            t = $0; sub(/.*--max-time=/, "", t); sub(/[^0-9].*/, "", t); if (t != "") timeout = t
        }
        END { if (queue != "") print queue "\t" procs "\t" tries "\t" timeout }
    ' "$conf"
}

_yml_generate() {
    local app="${1:-}"; shift||true
    unset ARG_save ARG_force 2>/dev/null || true
    parse_args "$@"
    [[ -z "$app" || "$app" == --* ]] && { error "Usage: cipi yml generate <app> [--save[=PATH]] [--force]"; exit 1; }
    app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    _yml_source_libs

    local out; out=$(mktemp)
    local domain php custom gen_env gen_name
    domain=$(app_get "$app" domain)
    php=$(app_get "$app" php)
    custom=$(app_get "$app" custom)
    gen_env=$(_yml_env_label "$app")
    gen_name=$(_yml_default_name "$gen_env")

    {
        echo "# ${gen_name} for '${app}' (${domain}) — generated on $(date '+%Y-%m-%d %H:%M:%S')"
        echo "# by: cipi yml generate ${app}"
        echo "#"
        echo "# This command prints the file. To write a copy on the server:"
        echo "#     cipi yml generate ${app} --save          # /home/${app}/${gen_name}"
        echo "#     cipi yml generate ${app} --save=PATH"
        echo "# Apply reads the copy committed in the repository, not the file --save writes."
        echo "#"
        echo "# This is the app's configuration as it stands on $(hostname) right now."
        echo "# Commit it at the root of the repository as ${gen_name}, then check it back with:"
        echo "#     cipi yml plan ${app}      (should report nothing to do)"
        echo "#"
        echo "# Environment: ${gen_env}. This app reads cipi-${gen_env}.yml before cipi.yml, so one"
        echo "# repository can carry a file per environment (cipi app edit ${app} --env=…)."
        echo "#"
        echo "# Not covered here, on purpose: the primary domain, the app's own"
        echo "# database, SSL certificates and anything else that is not safe to"
        echo "# drive from a file living in the repository."
        echo ""
        echo "version: 1"
        echo ""
        echo "app:"
        echo "  php: $(_yml_q "$php")"

        # ── aliases
        local aliases; aliases=$(vault_read apps.json | jq -r --arg a "$app" '(.[$a].aliases // [])[]' 2>/dev/null || true)
        if [[ -n "$aliases" ]]; then
            echo ""
            echo "  # The declared list replaces the current aliases: removing one here"
            echo "  # removes it from the server on the next apply."
            echo "  aliases:"
            local al
            while IFS= read -r al; do
                [[ -n "$al" ]] || continue
                echo "    - $(_yml_q "$al")"
            done <<< "$aliases"
        else
            echo ""
            echo "  # No aliases configured. Uncomment to declare some:"
            echo "  # aliases:"
            echo "  #   - \"www.${domain}\""
        fi

        # ── per-app php.ini overrides
        local ini_pairs; ini_pairs=$(vault_read apps.json | jq -r --arg a "$app" \
            '(.[$a].ini // {}) | to_entries[] | "\(.key)\t\(.value)"' 2>/dev/null || true)
        if [[ -n "$ini_pairs" ]]; then
            echo ""
            echo "  ini:"
            local k v
            while IFS=$'\t' read -r k v; do
                [[ -n "$k" ]] || continue
                echo "    ${k}: $(_yml_q "$v")"
            done <<< "$ini_pairs"
        else
            echo ""
            echo "  # No per-app php.ini overrides. This app follows the server-wide"
            echo "  # values (cipi ini list --app=${app}). Uncomment to pin some here:"
            echo "  # ini:"
            echo "  #   upload_max_filesize: 50M"
            echo "  #   post_max_size: 60M"
        fi

        # ── per-app limits (cipi app limits)
        local limits_json
        limits_json=$(vault_read apps.json | jq -c --arg a "$app" '.[$a].limits // {}')
        echo ""
        if [[ "$limits_json" != "{}" ]]; then
            echo "  # Per-app limits (cipi app limits). Only declared keys are reconciled."
            echo "  limits:"
            jq -r 'to_entries[] | "    \(.key): \(.value)"' <<< "$limits_json"
        else
            echo "  # No limits set (defaults: memory_limit 256M, fpm_max_children 5,"
            echo "  # request_timeout 300, octane_workers 2, worker_procs 1). Uncomment to pin some:"
            echo "  # limits:"
            echo "  #   memory_limit: 512M"
            echo "  #   fpm_max_children: 10"
            echo "  #   request_timeout: 900"
        fi

        # ── www ↔ apex canonical redirect
        local www_mode; www_mode=$(app_get "$app" www_redirect)
        [[ "$www_mode" == "to-root" || "$www_mode" == "from-root" ]] || www_mode="none"
        echo ""
        if [[ "$domain" == \*.* ]]; then
            echo "  # to-root (www → apex), from-root (apex → www) or none. For a wildcard"
            echo "  # primary the pair is the one of its base: ${domain#\*.} and www.${domain#\*.}."
        else
            echo "  # to-root (www → apex), from-root (apex → www) or none."
        fi
        echo "  www: ${www_mode}"

        # ── HTTP basic auth — user names only, never the hashes on this server
        local ba_users
        ba_users=$(cut -d: -f1 "/etc/nginx/cipi-basicauth/${app}.htpasswd" 2>/dev/null || true)
        echo ""
        if [[ "$(app_get "$app" basic_auth)" == "true" && -n "$ba_users" ]]; then
            echo "  # A user listed by name keeps the password already set on the server."
            echo "  # Users on the server that are not listed here are removed on apply."
            echo "  basic_auth:"
            echo "    users:"
            local bu
            while IFS= read -r bu; do
                [[ -n "$bu" ]] || continue
                echo "      - $(_yml_q "$bu")"
            done <<< "$ba_users"
        else
            echo "  basic_auth: false     # or a list of users — see: cipi yml example ${app}"
        fi

        # ── databases the app owns, beyond the one created with it
        local dbs="" eng db
        for eng in mariadb pgsql; do
            db_engine_is_installed "$eng" 2>/dev/null || continue
            while IFS= read -r db; do
                [[ -n "$db" ]] || continue
                [[ "$db" == "$app" ]] && continue
                [[ "$db" == "${app}_"* ]] || continue
                dbs="${dbs}${db}	${eng}"$'\n'
            done < <(db_list_databases "$eng" 2>/dev/null || true)
        done
        echo ""
        if [[ -n "$dbs" ]]; then
            echo "# Extra databases owned by this app. The app's own database ('${app}')"
            echo "# is created with the app and is deliberately not managed here."
            echo "databases:"
            while IFS=$'\t' read -r db eng; do
                [[ -n "$db" ]] || continue
                echo "  - name: $(_yml_q "$db")"
                echo "    engine: ${eng}"
            done <<< "$dbs"
        else
            echo "# No extra databases. A declared database must be named '${app}' or"
            echo "# '${app}_*' — nothing outside this app's namespace is accepted."
            echo "# databases:"
            echo "#   - name: ${app}_reporting"
        fi

        # ── workers
        local horizon workers reverb
        horizon=$(app_get "$app" horizon)
        workers=$(_yml_read_workers "$app")
        reverb="false"; [[ -n "$(app_get "$app" reverb)" ]] && reverb="true"
        echo ""
        echo "workers:"
        if [[ "$horizon" == "true" ]]; then
            echo "  horizon: true"
            [[ -n "$workers" ]] && echo "  # (queue workers are replaced by Horizon while it is on)"
        elif [[ -n "$workers" ]]; then
            echo "  horizon: false"
            echo "  queues:"
            local q procs tries timeout
            while IFS=$'\t' read -r q procs tries timeout; do
                [[ -n "$q" ]] || continue
                echo "    - queue: $(_yml_q "$q")"
                echo "      processes: ${procs:-1}"
                [[ "${tries:-3}" != "3" ]] && echo "      tries: ${tries}"
                [[ "${timeout:-3600}" != "3600" ]] && echo "      timeout: ${timeout}"
            done <<< "$workers"
        else
            echo "  horizon: false"
            echo "  # No queue workers configured. Uncomment to declare some:"
            echo "  # queues:"
            echo "  #   - queue: default"
            echo "  #     processes: 2"
        fi
        if [[ "$custom" != "true" ]]; then
            if [[ "$reverb" == "true" ]]; then
                echo "  # Laravel Reverb — nginx proxies /app and /apps to it on this domain."
                echo "  reverb: true"
            else
                echo "  reverb: false          # true adds a Reverb WebSocket server"
            fi
        fi

        # ── scheduler
        if [[ "$custom" != "true" ]]; then
            local sched="false"
            crontab -u "$app" -l 2>/dev/null | grep -qE '^\* \* \* \* \*.*schedule:run' && sched="true"
            echo ""
            echo "# Laravel scheduler (* * * * * artisan schedule:run)"
            echo "schedule: ${sched}"

            local srch="false"
            [[ "$(app_get "$app" search)" == "true" ]] && srch="true"
            echo ""
            echo "# Meilisearch for Laravel Scout (needs: cipi search install). Turning it"
            echo "# off here keeps the indexes; they are only dropped by root."
            echo "search: ${srch}"
        fi

        # ── force HTTPS
        echo ""
        if [[ "$(app_get "$app" force_https)" == "true" ]]; then
            echo "# The HTTP → HTTPS redirect is forced (cipi ssl force). It can only"
            echo "# ever be turned on from this file, never off."
            echo "ssl:"
            echo "  force_https: true"
        else
            echo "# Force the HTTP → HTTPS redirect. Needs a certificate first:"
            echo "# cipi ssl install ${app}"
            echo "# ssl:"
            echo "#   force_https: true"
        fi

        # ── healthcheck
        local hu he hg hpd hrb
        hu=$(app_get "$app" health_url)
        echo ""
        if [[ -n "$hu" ]]; then
            he=$(app_get "$app" health_expect); [[ -n "$he" ]] || he=200
            hg=$(app_get "$app" health_grace)
            hpd=$(app_get "$app" health_postdeploy)
            hrb=$(app_get "$app" health_rollback)
            echo "# Checked every 5 minutes and right after every deploy."
            echo "health:"
            echo "  url: $(_yml_q "$hu")"
            echo "  expect: ${he}"
            [[ -n "$hg" ]] && echo "  grace: ${hg}          # seconds to wait before the first probe"
            [[ "$hpd" == "false" ]] && echo "  postdeploy: false"
            if [[ "$hrb" == "true" ]]; then
                echo "  rollback_on_unhealthy: true   # undo a release that fails the check"
            fi
        else
            echo "# No healthcheck configured. The URL must be one of this app's own"
            echo "# domains. Uncomment to add one:"
            echo "# health:"
            echo "#   url: \"https://${domain}/up\""
            echo "#   expect: 200"
        fi

        # ── redirects and prefix proxies
        local rj; rj=$(vault_read apps.json | jq -c --arg a "$app" '{
            redirect: (.[$a].redirect // null),
            redirects: (.[$a].redirects // []),
            proxies: (.[$a].proxies // [])}')
        echo ""
        if [[ "$(jq -r '.redirect' <<< "$rj")" != "null" ]]; then
            echo "# Whole-app redirect. Path redirects and proxies below still apply first."
            echo "redirect:"
            [[ "$(jq -r '.redirect.enabled' <<< "$rj")" == "false" ]] && echo "  enabled: false"
            echo "  to: $(_yml_q "$(jq -r '.redirect.to' <<< "$rj")")"
            echo "  code: $(jq -r '.redirect.code // 301' <<< "$rj")"
            [[ "$(jq -r '.redirect.keep_path' <<< "$rj")" == "false" ]] && echo "  keep_path: false"
        else
            echo "# No whole-app redirect. Uncomment to send every request elsewhere:"
            echo "# redirect:"
            echo "#   to: \"https://new.example.com\""
            echo "#   code: 301"
        fi
        echo ""
        if [[ "$(jq '.redirects | length' <<< "$rj")" -gt 0 ]]; then
            echo "# The declared list replaces the current path redirects."
            echo "redirects:"
            local rf rt rc rk
            while IFS=$'\t' read -r rf rt rc rk; do
                [[ -n "$rf" ]] || continue
                echo "  - from: $(_yml_q "$rf")"
                echo "    to: $(_yml_q "$rt")"
                [[ "$rc" != "301" ]] && echo "    code: ${rc}"
                [[ "$rk" == "false" ]] && echo "    keep_path: false"
            done < <(jq -r '.redirects[] | [.from, .to, (.code // 301 | tostring), (.keep_path | tostring)] | @tsv' <<< "$rj")
        else
            echo "# No path redirects. A 'from' ending in / is a prefix."
            echo "# redirects:"
            echo "#   - from: /old-page"
            echo "#     to: /new-page"
        fi
        echo ""
        if [[ "$(jq '.proxies | length' <<< "$rj")" -gt 0 ]]; then
            echo "# The declared list replaces the current proxy prefixes."
            echo "proxies:"
            local pp pu ps ph pt pb
            while IFS=$'\t' read -r pp pu ps ph pt pb; do
                [[ -n "$pp" ]] || continue
                echo "  - prefix: $(_yml_q "$pp")"
                echo "    upstream: $(_yml_q "$pu")"
                [[ "$ps" == "true" ]] && echo "    strip_prefix: true"
                [[ "$ph" == "true" ]] && echo "    preserve_host: true"
                [[ "$pt" != "60" ]] && echo "    timeout: ${pt}"
                [[ "$pb" == "false" ]] && echo "    buffering: false"
            done < <(jq -r '.proxies[] | [.prefix, .upstream, (.strip_prefix | tostring), (.preserve_host | tostring), (.timeout // 60 | tostring), (.buffering | tostring)] | @tsv' <<< "$rj")
        else
            echo "# No proxy prefixes. Uncomment to route a prefix to another service:"
            echo "# proxies:"
            echo "#   - prefix: /api/"
            echo "#     upstream: \"http://127.0.0.1:3000\""
            echo "#     strip_prefix: true"
        fi

        # ── Node settings (Node apps only)
        if [[ "$(app_get "$app" runtime)" == "node" ]]; then
            local nmode; nmode=$(app_get "$app" node_mode)
            echo ""
            echo "# Node settings, read by each deploy before the build (needs: cipi yml auto ${app} on)."
            echo "node:"
            if [[ -n "$(app_binary_kind "$app")" ]]; then
                # A Laravel Rust or a Laravel Go app: the Node of its frontend
                # build, the build and the health route. What kind of app it is
                # is not a setting.
                echo "  version: $(app_get "$app" node_version)"
                echo "  build: $(_yml_q "$(app_get "$app" node_build)")"
                echo "  health_path: $(_yml_q "$(app_get "$app" node_health)")"
                nmode=""
            else
            [[ -n "$(app_get "$app" node_framework)" ]] && echo "  framework: $(app_get "$app" node_framework)"
            echo "  mode: ${nmode}"
            echo "  version: $(app_get "$app" node_version)"
            echo "  build: $(_yml_q "$(app_get "$app" node_build)")"
            fi
            if [[ -z "$nmode" ]]; then
                :
            elif [[ "$nmode" == "ssr" ]]; then
                echo "  start: $(_yml_q "$(app_get "$app" node_start)")"
                echo "  health_path: $(_yml_q "$(app_get "$app" node_health)")"
            else
                echo "  output: $(_yml_q "$(app_get "$app" node_output)")"
            fi
            local nshared; nshared=$(app_get "$app" node_shared_dirs)
            if [[ -n "$nmode" && -n "$nshared" ]]; then
                echo "  shared_dirs:"
                local sd; while IFS= read -r sd; do echo "    - $(_yml_q "$sd")"; done <<< "${nshared//,/$'\n'}"
            fi
        fi

        # ── deploy branch, recipe options (cipi app deploy-config) + post-deploy steps
        local gen_branch; gen_branch=$(app_get "$app" branch)
        [[ -n "$(app_get "$app" repository)" ]] || gen_branch=""
        echo ""
        if [[ "$custom" != "true" ]]; then
            local is_node_rt=false
            [[ "$(app_get "$app" runtime)" == "node" ]] && is_node_rt=true
            echo "# Deploy recipe options — the names and values of: cipi app deploy-config ${app}"
            echo "# Only declared keys are reconciled, and they apply from the next deploy."
            echo "deploy:"
            if [[ -n "$gen_branch" ]]; then
                echo "  branch: $(_yml_q "$gen_branch")   # the git branch this app deploys (cipi app edit --branch)"
            fi
            echo "  keep_releases: $(_deploy_cfg_keep_releases "$app")"
            if [[ "$is_node_rt" != true ]]; then
                echo "  migrate: $(_deploy_cfg_bool "$app" deploy_migrate true)"
                echo "  optimize: $(_deploy_cfg_bool "$app" deploy_optimize true)"
                echo "  storage_link: $(_deploy_cfg_bool "$app" deploy_storage_link true)"
                echo "  queue_restart: $(_deploy_cfg_bool "$app" deploy_queue_restart true)"
                echo "  horizon_terminate: $(_deploy_cfg_bool "$app" deploy_horizon_terminate true)"
                local xa; xa=$(vault_read apps.json | jq -r --arg a "$app" '(.[$a].extra_artisan // []) | join(" ")')
                if [[ -n "${xa// }" ]]; then
                    # shellcheck disable=SC2086
                    echo "  extra_artisan: $(_yml_flow $xa)"
                fi
            fi
            echo "  predeploy_snapshot: $(_deploy_cfg_bool "$app" predeploy_snapshot false)   # database snapshot before each deploy"
            echo "  # Seconds: the frontend build (60-3600), and every other command of the deploy (60-1800)."
            echo "  build_timeout: $(_yml_deploy_timeout "$app" build)"
            echo "  step_timeout: $(_yml_deploy_timeout "$app" step)"
            if declare -f shared_kind_of_app >/dev/null && [[ "$(shared_kind_of_app "$app")" != "node" ]]; then
                local gsd; gsd=$(app_get "$app" shared_dirs)
                echo "  # What the app writes beyond what its type shares, kept in ~/shared:"
                if [[ -n "$gsd" ]]; then
                    echo "  shared_dirs:"
                    local gd; while IFS= read -r gd; do echo "    - $(_yml_q "$gd")"; done <<< "${gsd//,/$'\n'}"
                else
                    echo "  # shared_dirs: [public/uploads]"
                fi
            fi
            if [[ "$is_node_rt" != true ]]; then
                local nbuild; nbuild=$(app_get "$app" node_build)
                echo "  # Asset build (npm, Vite…): runs inside the deploy, after composer install"
                echo "  # and before the release goes live. false = no build."
                if [[ -n "$nbuild" ]]; then
                    echo "  node_build: $(_yml_q "$nbuild")"
                else
                    echo "  node_build: false"
                    echo "  # node_build: \"npm ci && npm run build\""
                fi
            fi
            echo "  # Commands run after every successful deploy, once the release is live —"
            echo "  # not the place for the asset build (see node_build). Allowlisted runners:"
            echo "  # artisan, npm, npx, yarn, pnpm, composer, php, node."
            echo "  # post:"
            echo "  #   - artisan cache:clear"
            echo "  #   - artisan db:seed --class=ReferenceDataSeeder --force"
        elif [[ -n "$gen_branch" ]]; then
            echo "# The git branch this app deploys (cipi app edit --branch), applied from"
            echo "# the next deploy. A custom app has no deploy recipe, so post-deploy"
            echo "# commands are also where its asset build goes:"
            echo "deploy:"
            echo "  branch: $(_yml_q "$gen_branch")"
            echo "  # post:"
            echo "  #   - npm run build"
        else
            echo "# Post-deploy commands (run after every successful deploy). A custom app"
            echo "# has no deploy recipe, so this is also where its asset build goes."
            echo "# Uncomment and edit — or declare them here and commit:"
            echo "# deploy:"
            echo "#   post:"
            echo "#     - npm run build"
        fi

        # ── required .env variables
        echo ""
        echo "# Names (never values) this app's .env must carry — the plan is blocked"
        echo "# while one is missing or empty. Uncomment and list yours:"
        echo "# env:"
        echo "#   required: [ STRIPE_KEY, MAIL_HOST ]"

        # ── scheduled commands
        local crons_json ce
        crons_json=$(vault_read apps.json | jq -c --arg a "$app" '.[$a].yml_crons // []')
        echo ""
        if [[ "$crons_json" != "[]" ]]; then
            echo "# Scheduled commands managed from this file (the '# cipi-yml' lines of"
            echo "# the app user's crontab). The declared list replaces them."
            echo "crons:"
            while IFS= read -r ce; do
                [[ -n "$ce" ]] || continue
                if [[ "$(jq -r 'has("every")' <<< "$ce")" == "true" ]]; then
                    echo "  - every: $(jq -r '.every' <<< "$ce")"
                else
                    echo "  - cron: $(_yml_q "$(jq -r '.cron' <<< "$ce")")"
                fi
                local crun cargs
                crun=$(jq -r '.run' <<< "$ce")
                cargs=$(jq -r '[.argv[]?] | join(" ")' <<< "$ce")
                echo "    run: $(_yml_q "${crun}${cargs:+ ${cargs}}")"
            done < <(jq -c '.[]' <<< "$crons_json")
        else
            echo "# Scheduled commands, through the same runners as deploy.post. The"
            echo "# declared list replaces the '# cipi-yml' crontab entries."
            echo "# crons:"
            echo "#   - every: 30m"
            echo "#     run: artisan queue:prune-batches"
        fi

        # ── backup profiles this app owns
        local owned="" p
        if _bk_configured; then
            while IFS= read -r p; do
                [[ -n "$p" ]] || continue
                [[ "$p" == "$app" || "$p" == "${app}-"* ]] || continue
                owned="${owned}${p}"$'\n'
            done < <(_bk_profile_names)
        fi

        echo ""
        if [[ -n "$owned" ]]; then
            echo "backup:"
            echo "  profiles:"
            local scope enc every cron ret_keep ret_days ret_weeks
            while IFS= read -r p; do
                [[ -n "$p" ]] || continue
                scope=$(_bk_profile_get "$p" scope)
                cron=$(_bk_profile_get "$p" cron)
                enc=$(_bk_profile_get "$p" encrypt)
                echo "    - name: $(_yml_q "$p")"
                echo "      scope: ${scope}"

                local dbg exdbg extg
                dbg=$(_bk_profile_list_field "$p" databases | tr '\n' ' ')
                exdbg=$(_bk_profile_list_field "$p" exclude_databases | tr '\n' ' ')
                extg=$(_bk_profile_list_field "$p" exclude_tables | tr '\n' ' ')
                # shellcheck disable=SC2086
                [[ -n "${dbg// }"   ]] && echo "      databases: $(_yml_flow $dbg)"
                # shellcheck disable=SC2086
                [[ -n "${exdbg// }" ]] && echo "      exclude_databases: $(_yml_flow $exdbg)"
                # shellcheck disable=SC2086
                [[ -n "${extg// }"  ]] && echo "      exclude_tables: $(_yml_flow $extg)"
                # One per line: a path may hold a space.
                local -a expl=(); local xl
                while IFS= read -r xl; do [[ -n "$xl" ]] && expl+=("$xl"); done < <(_bk_profile_list_field "$p" exclude_paths)
                [[ ${#expl[@]} -gt 0 ]] && echo "      exclude_paths: $(_yml_flow "${expl[@]}")"

                if every=$(_yml_cron_to_every "$cron"); then
                    echo "      every: ${every}"
                else
                    echo "      cron: $(_yml_q "$cron")"
                fi

                local dests
                dests=$(_bk_profile_list_field "$p" destinations | tr '\n' ' ')
                # shellcheck disable=SC2086
                echo "      destinations: $(_yml_flow $dests)"
                [[ "$enc" == "true" ]] && echo "      encrypt: true"

                ret_keep=$(_bk_profiles_json  | jq -r --arg p "$p" '.[$p].retention.keep  // 0')
                ret_days=$(_bk_profiles_json  | jq -r --arg p "$p" '.[$p].retention.days  // 0')
                ret_weeks=$(_bk_profiles_json | jq -r --arg p "$p" '.[$p].retention.weeks // 0')
                [[ "$ret_keep"  -gt 0 ]] && echo "      keep: ${ret_keep}"
                [[ "$ret_days"  -gt 0 ]] && echo "      keep_days: ${ret_days}"
                [[ "$ret_weeks" -gt 0 ]] && echo "      keep_weeks: ${ret_weeks}"
            done <<< "$owned"
        else
            echo "# No backup profile belongs to this app yet. A profile declared here"
            echo "# must be named '${app}' or '${app}-*'; server-wide profiles such as"
            echo "# 'default' stay out of the repository on purpose."
            echo "# backup:"
            echo "#   profiles:"
            echo "#     - name: ${app}-db"
            echo "#       scope: db"
            echo "#       databases: [$(_yml_q "$app"), \"${app}_*\"]"
            echo "#       exclude_tables: [\"*.jobs\", \"*.telescope_*\"]"
            echo "#       every: 30m"
            echo "#       keep: 48"
            echo "#       destinations: [local]"
        fi
    } > "$out"

    # The generated file is fed straight back through the validator: emitting
    # something this same Cipi would reject is a bug, and better caught here
    # than after it has been committed.
    local check; check=$(_yml_parse "$out" "$app" 2>/dev/null || true)
    if [[ "$(echo "$check" | jq -r '.ok' 2>/dev/null)" != "true" ]]; then
        warn "The generated file did not pass validation — please report this:"
        echo "$check" | jq -r '.errors[]?' 2>/dev/null | sed 's/^/    /' >&2
        warn "It is printed below anyway so nothing is lost."
    fi

    if [[ -n "${ARG_save+x}" ]]; then
        _yml_generate_save "$app" "$out"
        return
    fi

    cat "$out"
    rm -f "$out"
}

# Write the generated file. Default path is the app's home, outside any
# release, so a later deploy does not wipe it. Apply still reads the copy
# that was committed into the repository.
_yml_generate_save() {
    local app="$1" src="$2" dest="${ARG_save}" dir tmp
    [[ "$dest" == "true" || -z "$dest" ]] && dest="/home/${app}/$(_yml_default_name "$(_yml_env_label "$app")")"
    if [[ "$dest" == *$'\n'* ]]; then
        error "Refusing to write ${dest}"
        rm -f "$src"
        exit 1
    fi
    case "$dest" in
        ".."|"../"*|*"/../"*|*"/..")
            error "Refusing to write ${dest}"
            rm -f "$src"
            exit 1
            ;;
    esac
    dir=$(dirname "$dest")
    # In the app's home the directory and the file are made by the app user
    # (app_as in common.sh); anywhere else it is the admin's own path.
    local in_home=false
    [[ "$dest" == "/home/${app}/"* ]] && in_home=true
    if [[ ! -d "$dir" ]]; then
        if [[ "$in_home" == true ]]; then
            app_mkdir "$app" "$dir" || { error "Cannot create ${dir}"; rm -f "$src"; exit 1; }
        else
            mkdir -p "$dir" || { error "Cannot create ${dir}"; rm -f "$src"; exit 1; }
        fi
    fi
    if [[ -d "$dest" ]]; then
        error "${dest} is a directory"
        rm -f "$src"
        exit 1
    fi
    if [[ -e "$dest" && "${ARG_force:-}" != "true" ]]; then
        error "Refusing to overwrite ${dest}"
        error "Re-run with --force, or pick another path: --save=PATH"
        rm -f "$src"
        exit 1
    fi
    if [[ "$in_home" == true ]]; then
        app_sh "$app" 't=$(mktemp "$1/.cipi.yml.XXXXXX") || exit 1
                       cat > "$t" && chmod 644 "$t" && mv "$t" "$2" || { rm -f "$t"; exit 1; }' "$dir" "$dest" < "$src" \
            || { error "Cannot write ${dest}"; rm -f "$src"; exit 1; }
    else
        tmp=$(mktemp "${dir}/.cipi.yml.XXXXXX") || { error "Cannot write ${dest}"; rm -f "$src"; exit 1; }
        cp "$src" "$tmp"
        chmod 644 "$tmp"
        mv "$tmp" "$dest"
    fi
    rm -f "$src"
    success "Wrote ${dest}"
    info "Commit it at the root of the repository. Apply reads that copy, not this file."
    info "Then: cipi yml plan ${app}"
}

# `cipi yml example [app]` — a blank, commented template.
#
# Given an app name it is written in that app's namespace, so the output
# validates as-is. Without one the placeholders say "example", which would fail
# validation for any real app — the namespacing rules are not negotiable, and a
# template that trips over them on first use is a trap rather than a starting
# point.
_yml_example() {
    local app="${1:-example}" domain="" php=""
    if [[ "$app" != "example" ]]; then
        validate_username "$app" || { error "Invalid app name: ${app}"; exit 1; }
        if app_exists "$app"; then
            domain=$(app_get "$app" domain)
            php=$(app_get "$app" php 2>/dev/null || true)
        fi
    fi
    [[ -n "$domain" ]] || domain="example.com"
    # The app's PHP, or the server's: a version that is installed here, so
    # the sample does not start with a blocker.
    validate_php_version "$php" || php=$(php_app_default)

    cat <<YMLEXAMPLE
# cipi.yml — declarative configuration for one Cipi app.
#
# This file is a catalogue: every section the file can declare, with sample
# values. Keep the sections you mean and delete the rest BEFORE you commit it
# — applied as it is, it would add aliases, redirects, a proxy, databases and
# backup profiles this app never asked for.
#
# Commit it at the root of your repository. After a deploy, run
#   cipi yml plan ${app}     to see what would change
#   cipi yml apply ${app}    to apply it
# or turn on automatic apply with
#   cipi yml auto ${app} on
#
# Only this app is ever touched: databases must be named ${app} or ${app}_*,
# and backup profiles ${app} or ${app}-*. Everything else is rejected.
#
# One repository, several apps: an app with environment label <env>
# (cipi app create --env, production by default) reads cipi-<env>.yml before
# cipi.yml — commit cipi-staging.yml next to cipi.yml and each app finds its own.
#
# Tip: to start from what the server already has, use
#   cipi yml generate ${app} --save
#   # or: cipi yml generate ${app} > cipi.yml

version: 1

app:
  # 8.3, 8.4, 8.5 or 8.6 — must already be installed (cipi php install ${php})
  php: "${php}"

  # The declared list replaces the current aliases: an alias you remove here
  # is removed from the server. The primary domain is not managed here.
  aliases:
    - "www.${domain}"
    - "*.${domain}"      # wildcard, for multi-tenant subdomains

  # Per-app php.ini overrides. Server-wide values stay with \`cipi ini set\`.
  ini:
    upload_max_filesize: 50M
    post_max_size: 60M
    memory_limit: 512M

  # Per-app limits (cipi app limits). Only the declared keys are reconciled;
  # the bounds are the CLI's (fpm_max_children from 1 to what the server's RAM
  # gives a pool — 50 at least; request_timeout 10-86400 seconds;
  # octane_workers 1-16, worker_procs 1-20) and a value outside them blocks
  # the plan.
  # limits:
  #   memory_limit: 512M
  #   fpm_max_children: 10
  #   request_timeout: 900

  # Canonical www redirect: to-root (www → apex), from-root (apex → www) or none.
  # The other name of the pair must be in the aliases above.
  www: to-root

  # HTTP basic auth in front of the app (ACME challenges stay public).
  # Never commit a password. A user listed by name keeps the password already set
  # on the server (cipi basicauth enable ${app} --user=NAME); password_hash takes
  # a bcrypt (cost 10+) or SHA-512 crypt hash:  htpasswd -nbB -C 12 NAME 'secret'
  # Server users not listed here are removed. "basic_auth: false" turns it off.
  basic_auth:
    users:
      - admin
      # - name: preview
      #   password_hash: "\$2y\$12\$…"

# Extra databases beyond the one created with the app.
# Credentials land in /home/${app}/shared/cipi-databases.env — never dropped.
databases:
  - name: ${app}_reporting
  - name: ${app}_analytics
    engine: pgsql          # mariadb (default) or pgsql

workers:
  horizon: false           # true replaces the queue workers below

  # Laravel Reverb. Cipi gives it a localhost port, a Supervisor program and an
  # nginx proxy for /app/{key} and /apps/{id}/… on this app's own domain, and
  # generates REVERB_APP_ID/KEY/SECRET (plus the VITE_ copies) in the .env the
  # first time it is enabled. An app with its own /app or /apps route cannot
  # use it behind the same domain — those paths belong to the Pusher protocol.
  reverb: false

  queues:
    - queue: default
      processes: 2
    - queue: emails
      processes: 1
      tries: 5
      timeout: 300

# Laravel scheduler (* * * * * artisan schedule:run)
schedule: true

# Meilisearch for Laravel Scout: a scoped key for indexes ${app}-* and the
# SCOUT_* / MEILISEARCH_* variables in .env. The engine itself is installed by
# root (cipi search install). false turns it off and keeps the indexes.
search: false

# Deploy recipe options (the same set as \`cipi app deploy-config\`) and
# commands to run after every successful deploy, from the live release
# directory. node_build is the asset build: it runs inside the deploy, after
# composer install and before the release goes live. Each post step uses an
# allowlisted runner — no shell, no pipes, no free-form scripts — and runs
# only once the release is already live. post runs on both 'cipi deploy' and
# the Git webhook and does not require 'cipi yml auto'.
deploy:
  # branch: main              # the git branch this app deploys (cipi app edit --branch),
  #                           # from the next deploy — e.g. develop in cipi-staging.yml
  # keep_releases: 5          # releases kept for rollback (1-20)
  # migrate: false            # skip artisan:migrate in the recipe
  # optimize: true            # artisan:optimize after vendors
  # storage_link: true        # artisan:storage:link after vendors
  # queue_restart: true       # artisan:queue:restart after the symlink
  # horizon_terminate: true   # horizon:terminate before the symlink
  # extra_artisan: [ "view:clear" ]   # extra artisan commands in the recipe
  # predeploy_snapshot: true  # database snapshot before each deploy
  # node_build: "npm ci && npm run build"   # asset build, before the release goes live
  # build_timeout: 1800       # seconds the frontend build may run (60-3600)
  # step_timeout: 300         # seconds every other command may run (60-1800)
  # shared_dirs: [public/uploads]   # what the app writes beyond its type's (storage/, var/log…), kept in ~/shared
  post:
    - artisan cache:clear
    - artisan scout:import --force
    - composer dump-autoload -o
  # post_on_failure: abort   # default warn — log + email, leave the release live

# Force the HTTP → HTTPS redirect (cipi ssl force). It needs a certificate
# (cipi ssl install ${app}) and can only ever be turned on from this file.
# ssl:
#   force_https: true

# Names (never values) the app's .env must carry: the plan is blocked while
# one is missing or empty, so code that expects them is never deployed blind.
# env:
#   required: [ STRIPE_KEY, MAIL_HOST ]

# Scheduled commands, through the same allowlisted runners as deploy.post.
# The declared list replaces the '# cipi-yml' lines of the app's crontab and
# never touches the rest of it (the Laravel scheduler included).
# crons:
#   - every: 30m              # 5m/10m/15m/20m/30m, 1h..12h, 1d..28d
#     run: artisan queue:prune-batches
#   - cron: "15 3 * * *"      # or five cron fields
#     run: php scripts/cleanup.php

# HTTP healthcheck. Probed every 5 minutes and right after every deploy: the
# deploy's own verdict then says whether the release answers. The URL must be
# one of this app's own domains and must exist — Laravel serves /up only when
# the health route is on (bootstrap/app.php: health: '/up'). Off until you
# uncomment it:
# health:
#   url: "https://${domain}/up"
#   expect: 200
#   # grace: 8                      # seconds before the first probe after a deploy
#   # postdeploy: false             # skip the check right after a deploy
#   # rollback_on_unhealthy: true   # undo a release that fails the check
#   #                               # (the code symlink only — migrations are NOT undone)
# "health: {enabled: false}" removes a healthcheck already set on the server.

# Whole-app redirect (every name of the app, www included, in one hop).
# ACME stays public, and the redirects/proxies below keep working.
# redirect:
#   to: "https://new.example.com"
#   code: 301              # 301, 302, 307 or 308
#   keep_path: true        # /a?b → https://new.example.com/a?b
#   enabled: true          # false keeps the target but serves the app again
# "redirect: {enabled: false}" removes it.

# Path redirects. The declared list replaces the current one.
# A 'from' ending in / is a prefix and carries the rest of the path over.
redirects:
  - from: /old-page
    to: /new-page
  - from: /blog/
    to: "https://blog.${domain}/"
    code: 308

# Reverse proxy on a prefix. The declared list replaces the current one.
# Refused from this file: Cipi's own local ports (databases, Valkey, SSH,
# another app's Octane/Reverb) and link-local / metadata addresses.
proxies:
  - prefix: /api/
    upstream: "http://127.0.0.1:3000"
    strip_prefix: true     # /api/users → upstream/users
    # preserve_host: true
    # timeout: 60          # seconds, 1-3600
    # buffering: false     # for SSE, long polling, streamed downloads

# Node apps only (cipi app create --node=…). Read by each deploy right after the
# checkout, so the commit that changes them is built and started with them.
# Needs: cipi yml auto ${app} on. A new Node major is installed by root first.
# node:
#   framework: next        # next nuxt sveltekit astro remix vite — fills the rest
#   mode: ssr              # spa | static | ssr
#   version: 22            # even (LTS) major
#   build: npm run build
#   start: npx next start -H 127.0.0.1   # ssr: runs without a shell
#   health_path: /         # ssr: must answer below 500 before nginx switches
#   output: dist           # spa/static: the directory nginx serves
#   shared_dirs: [media]   # what the app writes to (uploads): kept in ~/shared, linked into every release

# Backup strategy for this app. Profile names must be ${app} or ${app}-*.
backup:
  profiles:
    # Frequent, cheap: databases only, without the noisy tables.
    - name: ${app}-db
      scope: db
      databases: ["${app}", "${app}_*", "tenant_*"]
      exclude_tables: ["*.jobs", "*.failed_jobs", "*.telescope_*"]
      every: 30m           # 5m/10m/15m/20m/30m, 1h..12h, 1d..28d
      keep: 48             # keep the last 48 runs
      destinations: [local]

    # Slower, complete, off-site and encrypted.
    - name: ${app}-nightly
      scope: all           # all | files | db
      exclude_paths: ["storage/app/uploads"]   # kept elsewhere (rsync): left out of the archive
      cron: "0 2 * * *"    # or use \`every:\`
      keep_days: 14
      destinations: [local, offsite]   # local and/or destinations by name —
                           # cipi backup destination add offsite (S3 or SFTP)
      encrypt: true
YMLEXAMPLE
}
