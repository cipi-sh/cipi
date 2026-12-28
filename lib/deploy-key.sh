#!/bin/bash
#############################################
# Cipi — the deploy key of an app
#
#   cipi app deploy-key <app> [--json] [--raw]       the key to put on the repository
#   cipi app deploy-key <app> --regenerate [--manual] [--yes] [--json]
#                                                    a new key in its place
#   (the same: cipi app <app> deploy-key …, and cipi deploy <app> --key)
#
# The key an app reads its repository with is ~/.ssh/id_ed25519 of the app
# user — the key Deployer signs in to localhost with, too, so it is also in
# ~/.ssh/authorized_keys. AWS CodeCommit takes no ed25519 key: there the
# repository is read with ~/.ssh/id_rsa (git.sh, _codecommit_app_pubkey), and
# that is the key shown and regenerated for it.
#
# --regenerate makes the new pair beside the old one (*.cipi-new) as the app
# user. With a token for the repository's forge (cipi git status) the new key
# is put on the repository first: if the forge refuses it nothing changes and
# the app goes on with the key it has. Then the pair takes the old one's
# place, authorized_keys gets the new line, and the old key is taken off the
# forge — by the ID Cipi saved and wherever else the forge has it. Without a
# token Cipi cannot reach the repository: the new key is made all the same
# (on a terminal, after a question), and the output says where to add it and
# which old key to remove; deploys fail until it is there.
#
# A token that is saved and cannot manage this repository's keys — a
# fine-grained one that does not list it, an account that is not an admin of
# it — must not make a new key impossible (5.34.0 as first written did: the
# forge's refusal was the end of the command, whatever the reason, and the
# key someone added by hand could never be replaced). On a terminal the
# refusal is shown and the question is asked: the new key all the same, to
# add by hand? --manual does not ask the forge at all. Without a terminal and
# without --manual a refusal still changes nothing.
#############################################

declare -f _git_detect_provider >/dev/null 2>&1 || source "${CIPI_LIB}/git.sh"

# The file of the key the repository reads: id_rsa.pub on CodeCommit (when
# the app has one), id_ed25519.pub everywhere else.
_dk_key_file() {   # <app>
    local app="$1" provider ssh="/home/${1}/.ssh"
    provider=$(_dk_provider "$app")
    if [[ "$provider" == "codecommit" && -f "${ssh}/id_rsa.pub" ]]; then
        printf '%s' "${ssh}/id_rsa.pub"
    else
        printf '%s' "${ssh}/id_ed25519.pub"
    fi
}

# The forge of the app's repository: the one Cipi saved, else the one its URL
# names. Empty with no repository, a public one that is not yours, or a git
# host Cipi has no API for (Gitea, Forgejo, a server of your own).
_dk_provider() {   # <app>
    local app="$1" repository provider
    repository=$(app_get "$app" repository)
    [[ -n "$repository" && "$(app_get "$app" git_public)" != "true" ]] || return 0
    provider=$(app_get "$app" git_provider)
    [[ -n "$provider" ]] || provider=$(_git_detect_provider "$repository")
    printf '%s' "$provider"
}

_dk_fingerprint() {   # <public key>
    [[ -n "${1:-}" ]] || return 0
    printf '%s\n' "$1" | ssh-keygen -lf - 2>/dev/null | awk '{ print $2 }' || true
}

_dk_type() {   # <public key>
    awk '{ sub(/^ssh-/, "", $1); print $1 }' <<< "${1:-}"
}

# Hub has no SSH: the app reads its repository there with a deploy token of its
# own (git.sh), and this key only signs Deployer in to this server.
_dk_by_token() {   # <provider>
    [[ "${1:-}" == "hub" ]]
}

# Where the key goes on each forge — one line for a known one, all of them
# for a repository Cipi has no API for.
_dk_where() {   # <provider>
    case "${1:-}" in
        github)     echo "GitHub: repository → Settings → Deploy keys → Add deploy key" ;;
        gitlab)     echo "GitLab: repository → Settings → Repository → Deploy keys" ;;
        bitbucket)  echo "Bitbucket: repository → Repository settings → Access keys" ;;
        azure)      echo "Azure DevOps: User settings → SSH public keys" ;;
        origin)     echo "Origin: origin ssh-key add ~/.ssh/id_ed25519.pub (an SSH key of the account)" ;;
        codecommit) echo "CodeCommit: IAM → the user → Security credentials → Upload SSH public key" ;;
        *)
            echo "GitHub:     repository → Settings → Deploy keys → Add deploy key"
            echo "GitLab:     repository → Settings → Repository → Deploy keys"
            echo "Bitbucket:  repository → Repository settings → Access keys"
            echo "Gitea:      repository → Settings → Deploy keys → Add key"
            echo "Forgejo:    repository → Settings → Deploy keys → Add key"
            echo "Azure:      User settings → SSH public keys"
            echo "CodeCommit: IAM → the user → Security credentials → Upload SSH public key"
            echo "Other:      append it to ~/.ssh/authorized_keys of the git user on the git server"
            ;;
    esac
}

# Everything about the key, as JSON: what the panel and the API read, and
# what the human output is printed from.
_dk_json() {   # <app>
    local app="$1" kf pub="" repository branch public=false provider key_id label="" where
    kf=$(_dk_key_file "$app")
    [[ -f "$kf" ]] && pub=$(app_read "$app" "$kf" | head -1 || true)
    repository=$(app_get "$app" repository)
    branch=$(app_get "$app" branch)
    [[ "$(app_get "$app" git_public)" == "true" ]] && public=true
    provider=$(_dk_provider "$app")
    key_id=$(app_get "$app" git_deploy_key_id); [[ "$key_id" == "null" ]] && key_id=""
    [[ -n "$provider" ]] && label=$(_git_provider_label "$provider")
    where=$(_dk_where "$provider")
    # The ID saved for Hub is the token's: this key is on no repository.
    local by_token=false
    _dk_by_token "$provider" && { by_token=true; key_id=""; }
    local ready=false
    [[ -n "$provider" ]] && _git_provider_ready "$provider" && ready=true
    jq -n --arg app "$app" --arg pub "$pub" --arg type "$(_dk_type "$pub")" --arg fp "$(_dk_fingerprint "$pub")" \
        --arg repository "$repository" --arg branch "$branch" --argjson public "$public" \
        --arg provider "$provider" --arg label "$label" --arg key_id "$key_id" --argjson token "$ready" \
        --argjson by_token "$by_token" --arg where "$where" '{
        app: $app,
        public_key: (if $pub == "" then null else $pub end),
        type: (if $pub == "" then null else $type end),
        fingerprint: (if $fp == "" then null else $fp end),
        repository: (if $repository == "" then null else $repository end),
        branch: (if $repository == "" then null elif $branch == "" then "main" else $branch end),
        public_repository: $public,
        needed: ($repository != "" and ($public | not) and ($by_token | not)),
        reads_with: (if $repository == "" or $public then null elif $by_token then "token" else "key" end),
        provider: (if $provider == "" then null else $provider end),
        provider_label: (if $label == "" then null else $label end),
        token: $token,
        registered: ($provider != "" and $key_id != ""),
        key_id: (if $key_id == "" then null else $key_id end),
        title: ("cipi:" + $app),
        where: (if $repository == "" or $public or $by_token then [] else ($where | split("\n") | map(select(. != ""))) end)
    }'
}

_dk_show() {   # <app>
    local app="$1" j pub
    j=$(_dk_json "$app")
    pub=$(jq -r '.public_key // empty' <<< "$j")
    if [[ "${ARG_json:-}" == "true" ]]; then printf '%s\n' "$j"; return 0; fi
    if [[ -z "$pub" ]]; then
        error "'${app}' has no deploy key ($(_dk_key_file "$app")) — make one: cipi app deploy-key ${app} --regenerate"
        exit 1
    fi
    if [[ "${ARG_raw:-}" == "true" ]]; then printf '%s\n' "$pub"; return 0; fi

    local repository branch provider label
    repository=$(jq -r '.repository // empty' <<< "$j")
    branch=$(jq -r '.branch // empty' <<< "$j")
    provider=$(jq -r '.provider // empty' <<< "$j")
    label=$(jq -r '.provider_label // empty' <<< "$j")

    echo -e "\n${BOLD}Deploy key of '${app}'${NC}\n"
    echo -e "${CYAN}${pub}${NC}\n"
    printf "  %-12s %s ${DIM}(%s)${NC}\n" "Fingerprint" "$(jq -r '.fingerprint' <<< "$j")" "$(jq -r '.type' <<< "$j")"
    if [[ -z "$repository" ]]; then
        printf "  %-12s ${DIM}%s${NC}\n" "Repository" "none — the key reads no repository"
    elif [[ "$(jq -r '.public_repository' <<< "$j")" == "true" ]]; then
        printf "  %-12s %s\n" "Repository" "$repository"
        printf "  %-12s ${DIM}%s${NC}\n" "" "public and not yours, read over https: no deploy key on it"
    elif _dk_by_token "$provider"; then
        printf "  %-12s %s ${DIM}(%s)${NC}\n" "Repository" "$repository" "$branch"
        printf "  %-12s ${DIM}%s${NC}\n" "" "on Hub, read with a deploy token of the app's own: this key is not needed there"
        printf "  %-12s ${DIM}%s${NC}\n" "" "a new token: cipi git refresh ${app}"
    else
        printf "  %-12s %s ${DIM}(%s)${NC}\n" "Repository" "$repository" "$branch"
        if [[ "$(jq -r '.registered' <<< "$j")" == "true" ]]; then
            printf "  %-12s ${GREEN}%s${NC} ${DIM}(ID %s, \"cipi:%s\", read only)${NC}\n" "On ${label}" "added by Cipi ✓" "$(jq -r '.key_id' <<< "$j")" "$app"
        else
            echo ""
            echo -e "  ${YELLOW}Add it to the repository, read access only${NC} — deploys fail without it:"
            _dk_where "$provider" | sed 's/^/    /'
            if [[ -n "$provider" && "$provider" != "codecommit" ]]; then
                echo -e "  ${DIM}Or save a ${label} token and Cipi adds it for you: $(_git_token_hint "$provider") && cipi git refresh ${app}${NC}"
            elif [[ "$provider" == "codecommit" ]]; then
                echo -e "  ${DIM}Or save the IAM credentials and Cipi uploads it: $(_git_token_hint "$provider") && cipi git refresh ${app}${NC}"
            else
                echo -e "  ${DIM}A git server on another port, or a host key not known yet: cipi deploy ${app} --trust-host=<host[:port]>${NC}"
            fi
        fi
    fi
    echo ""
    [[ -n "$repository" && "$(jq -r '.public_repository' <<< "$j")" != "true" ]] \
        && echo -e "  ${DIM}Can it read the repository: cipi git check ${app}${NC}"
    echo -e "  ${DIM}A new key in its place: cipi app deploy-key ${app} --regenerate${NC}"
    echo ""
}

# A new pair at <path>, made by the app user.
_dk_keygen() {   # <app> ed25519|rsa <path>
    local app="$1" type="$2" path="$3"
    app_rm "$app" "$path" "${path}.pub"
    if [[ "$type" == "rsa" ]]; then
        app_as "$app" ssh-keygen -t rsa -b 4096 -C "${app}@cipi-codecommit" -f "$path" -N "" -q < /dev/null >/dev/null
    else
        app_as "$app" ssh-keygen -t ed25519 -C "${app}@cipi" -f "$path" -N "" -q < /dev/null >/dev/null
    fi
}

# The new pair over the old one, renamed by the app user: the private key
# first, so the public key never names a key that is not there yet.
_dk_install() {   # <app> <new path> <path>
    local app="$1" new="$2" path="$3"
    _app_own_check "$app" "$path"
    # shellcheck disable=SC2016
    app_sh "$app" 'set -e
        mv -f "$1" "$3"; chmod 600 "$3"
        mv -f "$2" "$4"; chmod 644 "$4"' "$new" "${new}.pub" "$path" "${path}.pub" < /dev/null
}

_dk_discard() {   # <app>
    local ssh="/home/${1}/.ssh"
    app_rm "$1" "${ssh}/id_ed25519.cipi-new" "${ssh}/id_ed25519.cipi-new.pub" \
        "${ssh}/id_rsa.cipi-new" "${ssh}/id_rsa.cipi-new.pub" || true
}

_dk_regenerate() {   # <app>
    local app="$1"
    local ssh="/home/${app}/.ssh"
    local repository branch public provider label="" key_id repo_id="" forge_type="ed25519" auto=false
    local manual=false token=false forge_error=""
    [[ "${ARG_manual:-}" == "true" ]] && manual=true
    repository=$(app_get "$app" repository)
    branch=$(app_get "$app" branch); branch="${branch:-main}"
    public=$(app_get "$app" git_public)
    key_id=$(app_get "$app" git_deploy_key_id); [[ "$key_id" == "null" ]] && key_id=""
    provider=$(_dk_provider "$app")
    [[ -n "$provider" ]] && label=$(_git_provider_label "$provider")
    [[ "$provider" == "codecommit" ]] && forge_type="rsa"
    # On Hub the token reads the repository, and it stays: only the key of this
    # server changes, as for an app whose repository needs no key.
    local by_token=false
    _dk_by_token "$provider" && { by_token=true; key_id=""; }
    if [[ -n "$provider" && "$by_token" != true ]] && _git_provider_ready "$provider"; then
        token=true
        repo_id=$(_git_parse_repo "$provider" "$repository")
        [[ "$manual" == true ]] || auto=true
    fi

    # A deploy that is running reads the repository, and signs in here, with
    # the key that is about to change.
    declare -f _deploy_live_pids >/dev/null 2>&1 || source "${CIPI_LIB}/deploy.sh"
    if [[ -n "$(_deploy_live_pids "$app")" ]]; then
        error "A deploy of '${app}' is running, with the key in use — wait for it: cipi deploy ${app} --status"
        exit 1
    fi

    # The repository needs the key, and Cipi cannot put it there.
    if [[ -n "$repository" && "$public" != "true" && "$by_token" != true && "$auto" != true ]]; then
        if [[ "$manual" == true && "$token" == true ]]; then
            warn "--manual: ${label} is not asked — deploys of '${app}' fail until you add the new key to the repository"
        elif [[ -n "$provider" ]]; then
            warn "No ${label} token is saved: Cipi cannot put the new key on the repository, and deploys of '${app}' fail until you add it"
        else
            warn "Cipi cannot reach this git host: deploys of '${app}' fail until you add the new key to the repository"
        fi
        if [[ -t 0 && "${ARG_yes:-}" != "true" && "${ARG_force:-}" != "true" ]]; then
            confirm "Regenerate the deploy key of '${app}'?" || { info "Cancelled — the key is unchanged"; exit 0; }
        fi
    fi

    local old_ed="" old_forge="" new_ed="" new_forge=""
    [[ -f "${ssh}/id_ed25519.pub" ]] && old_ed=$(app_read "$app" "${ssh}/id_ed25519.pub" | head -1 || true)
    if [[ "$forge_type" == "rsa" ]]; then
        [[ -f "${ssh}/id_rsa.pub" ]] && old_forge=$(app_read "$app" "${ssh}/id_rsa.pub" | head -1 || true)
    else
        old_forge="$old_ed"
    fi
    local old_fp; old_fp=$(_dk_fingerprint "$old_forge")

    step "New deploy key..."
    app_mkdir "$app" "$ssh" 700 || { error "Could not make ${ssh}"; exit 1; }
    _dk_discard "$app"
    if ! _dk_keygen "$app" ed25519 "${ssh}/id_ed25519.cipi-new"; then
        _dk_discard "$app"; error "ssh-keygen failed: the key is unchanged"; exit 1
    fi
    new_ed=$(app_read "$app" "${ssh}/id_ed25519.cipi-new.pub" | head -1 || true)
    if [[ "$forge_type" == "rsa" ]]; then
        if ! _dk_keygen "$app" rsa "${ssh}/id_rsa.cipi-new"; then
            _dk_discard "$app"; error "ssh-keygen failed: the key is unchanged"; exit 1
        fi
        new_forge=$(app_read "$app" "${ssh}/id_rsa.cipi-new.pub" | head -1 || true)
    else
        new_forge="$new_ed"
    fi
    if [[ -z "$new_ed" || -z "$new_forge" ]]; then
        _dk_discard "$app"; error "The new key could not be read: the key is unchanged"; exit 1
    fi

    # On the repository before anything here changes: a refusal leaves the
    # app as it was.
    local new_id="" registered=false out=""
    if [[ "$auto" == true ]]; then
        step "${label}: the new key on the repository..."
        if out=$(_git_add_deploy_key "$provider" "$repo_id" "cipi:${app}" "$new_forge" 2>&1) \
                && [[ -n "$out" && "$out" != "null" ]]; then
            new_id=$(tail -1 <<< "$out")
        fi
        if [[ -z "$new_id" || "$new_id" == "null" ]]; then
            new_id=""
            forge_error=$(_git_last_message "$out")
            error "${label} did not take the new key${forge_error:+: ${forge_error}}"
            # The token is the forge's business and the key is the app's: a
            # token that cannot manage this repository is no reason to keep a
            # key that has to go. Asked, because deploys fail until the new
            # one is on the repository.
            if [[ -t 0 && "${ARG_yes:-}" != "true" && "${ARG_force:-}" != "true" ]] \
                    && { echo ""; warn "Without ${label}, the new key is yours to add to the repository: deploys of '${app}' fail until it is there"; \
                         confirm "Make the new key all the same?"; }; then
                auto=false
                manual=true
            else
                _dk_discard "$app"
                info "Nothing changed: '${app}' still reads the repository with its key (${old_fp:-none})"
                info "Check the token ($(_git_token_hint "$provider")), then: cipi app deploy-key ${app} --regenerate"
                info "Or without ${label} — the new key made here, added to the repository by hand: cipi app deploy-key ${app} --regenerate --manual"
                exit 1
            fi
        else
            registered=true
        fi
    fi

    if ! _dk_install "$app" "${ssh}/id_ed25519.cipi-new" "${ssh}/id_ed25519"; then
        [[ "$registered" == true ]] && _git_remove_deploy_key "$provider" "$repo_id" "$new_id" >/dev/null 2>&1
        _dk_discard "$app"; error "The new key could not take the old one's place: the key is unchanged"; exit 1
    fi
    _git_authorized_keys_swap "$app" "$old_ed" "$new_ed" \
        || warn "The new key is not in /home/${app}/.ssh/authorized_keys: a deploy cannot sign in to localhost until its line is there"
    if [[ "$forge_type" == "rsa" ]]; then
        if ! _dk_install "$app" "${ssh}/id_rsa.cipi-new" "${ssh}/id_rsa"; then
            [[ "$registered" == true ]] && _git_remove_deploy_key "$provider" "$repo_id" "$new_id" >/dev/null 2>&1
            _dk_discard "$app"
            error "The new CodeCommit key could not take the old one's place: CodeCommit still reads with the old one — run again"
            exit 1
        fi
    fi
    app_as "$app" chmod 700 "$ssh" < /dev/null || true
    success "New key in place"

    # The old key off the repository: by the ID Cipi saved, and under any
    # other ID the forge has it.
    local removed=true old_ids="" id
    if [[ "$registered" == true ]]; then
        [[ "$provider" == "codecommit" ]] && _codecommit_write_ssh_config "$app" "$new_id"
        app_set "$app" git_provider "$provider"
        _git_app_set_id "$app" git_deploy_key_id "$new_id"
        [[ -n "$key_id" && "$key_id" != "$new_id" ]] && old_ids="$key_id"
        if [[ -n "$old_forge" ]]; then
            id=$(_git_find_deploy_key_id "$provider" "$repo_id" "$old_forge" 2>/dev/null) || id=""
            [[ -n "$id" && "$id" != "null" && "$id" != "$new_id" && " ${old_ids} " != *" ${id} "* ]] && old_ids+=" ${id}"
        fi
        for id in $old_ids; do
            _git_remove_deploy_key "$provider" "$repo_id" "$id" >/dev/null 2>&1 || removed=false
        done
        if [[ "$removed" == true ]]; then
            success "${label}: the new key is on the repository (ID ${new_id})${old_ids:+, the old one removed}"
        else
            warn "${label}: the new key is on the repository (ID ${new_id}), but the old one could not be removed — remove it by hand (${old_fp})"
        fi
    elif [[ -n "$key_id" ]]; then
        # The ID Cipi saved was the old key's: the new one is on no forge yet.
        app_unset "$app" git_deploy_key_id
    fi

    # Read with the new key, where it was put on the repository.
    local access="" access_error=""
    if [[ "$registered" == true ]]; then
        step "Repository access..."
        local rc=0
        _git_ls_remote "$app" "$repository" "$branch" || rc=$?
        case $rc in
            0) access="ok";       success "Repository reachable with the new key — branch '${branch}' found" ;;
            2) access="nobranch"; warn "Repository reachable with the new key, but it has no branch '${branch}'" ;;
            *) access="denied";   access_error="${GIT_ACCESS_ERROR:-}"
               warn "Cannot read the repository with the new key${access_error:+: ${access_error}} — check again in a moment: cipi git check ${app}" ;;
        esac
    fi

    local new_fp; new_fp=$(_dk_fingerprint "$new_forge")
    log_action "DEPLOY KEY REGENERATED: ${app} provider=${provider:-none} registered=${registered}$([[ "$manual" == true ]] && echo " manual=true") old=${old_fp:-none} new=${new_fp}"
    cipi_notify \
        "Cipi deploy key regenerated: ${app} on $(hostname)" \
        "The deploy key of ${app} was replaced.\n\nServer: $(hostname)\nApp: ${app}\nRepository: ${repository:-none}\nOld key: ${old_fp:-none}\nNew key: ${new_fp}\nOn the repository: $([[ "$registered" == true ]] && echo "added by Cipi (${label})" || { [[ "$by_token" == true ]] && echo "nothing to change, Hub is read with a deploy token" || echo "to be added by hand"; })\nTime: $(notify_now)" \
        git_configure

    echo -e "\n${BOLD}Deploy key of '${app}'${NC}\n"
    echo -e "${CYAN}${new_forge}${NC}\n"
    printf "  %-12s %s ${DIM}(was %s)${NC}\n" "Fingerprint" "$new_fp" "${old_fp:-none}"
    if [[ -z "$repository" ]]; then
        printf "  %-12s ${DIM}%s${NC}\n" "Repository" "none — the key reads no repository"
    elif [[ "$public" == "true" ]]; then
        printf "  %-12s ${DIM}%s${NC}\n" "Repository" "public and not yours, read over https: nothing to change on it"
    elif [[ "$by_token" == true ]]; then
        printf "  %-12s ${DIM}%s${NC}\n" "Repository" "on Hub, read with the app's deploy token: nothing to change on it"
    elif [[ "$registered" != true ]]; then
        echo ""
        echo -e "  ${YELLOW}Add it to the repository, read access only — deploys fail until it is there:${NC}"
        _dk_where "$provider" | sed 's/^/    /'
        [[ -n "$old_fp" ]] && echo -e "  ${YELLOW}Then remove the old key${NC} (${old_fp}) from it."
        [[ "$token" == true && -z "$forge_error" ]] \
            && echo -e "  ${DIM}${label} was not asked (--manual). When the token can manage the repository: cipi git refresh ${app}${NC}"
        [[ -n "$forge_error" ]] \
            && echo -e "  ${DIM}When the ${label} token can manage the repository, Cipi takes it over: cipi git refresh ${app}${NC}"
        echo -e "  ${DIM}Then check: cipi git check ${app}${NC}"
    fi
    echo ""

    if [[ "${ARG_json:-}" == "true" ]]; then
        _dk_json "$app" | jq --argjson registered "$registered" --arg old "$old_fp" --arg access "$access" \
            --arg error "$access_error" --argjson removed "$removed" \
            --argjson manual "$manual" --arg forge_error "$forge_error" '. + {
            regenerated: true,
            manual: $manual,
            forge_error: (if $forge_error == "" then null else $forge_error end),
            previous_fingerprint: (if $old == "" then null else $old end),
            registered: $registered,
            previous_removed: (if $registered then $removed else false end),
            repository_access: (if $access == "" then null else $access end),
            repository_error: (if $error == "" then null else $error end)
        }' >&3
    fi
}

# cipi app deploy-key <app> [--regenerate [--manual] [--yes]] [--json] [--raw]
app_deploy_key_cmd() {
    local app="${1:-}"; shift || true
    if [[ -z "$app" || "$app" == --* ]]; then
        error "Usage: cipi app deploy-key <app> [--json] [--raw]  ·  cipi app deploy-key <app> --regenerate [--manual] [--yes] [--json]"
        exit 1
    fi
    app_exists "$app" || { error "App '$app' not found"; exit 1; }
    unset ARG_json ARG_raw ARG_regenerate ARG_yes ARG_force ARG_manual
    parse_args "$@"
    local a
    for a in "$@"; do
        [[ "$a" == --* ]] && continue
        case "$a" in
            show) ;;
            regenerate) ARG_regenerate=true ;;
            *) error "Unknown: ${a} — cipi app deploy-key <app> [--regenerate]"; exit 1 ;;
        esac
    done
    if [[ "${ARG_regenerate:-}" == "true" ]]; then
        # With --json the answer alone is on standard output; the steps go to
        # standard error.
        if [[ "${ARG_json:-}" == "true" ]]; then exec 3>&1 1>&2; fi
        _dk_regenerate "$app"
    else
        _dk_show "$app"
    fi
}
