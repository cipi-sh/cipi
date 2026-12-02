#!/bin/bash
# 5.23.2: the branch of an app nobody chose a branch for, and a release for
# the panel.
#  The report: a Laravel Rust app made from the panel for a copy of Laravel's
#  skeleton (laravel/rust — one branch, 0.x) was given "main", which the form
#  had filled in, and its first deploy ended at git's "fatal: not a valid
#  object name: main".
#  - git_remote_branches / git_branch_pick (lib/git.sh), over real git
#    repositories made here: main when the repository has it, else the branch
#    it calls its default, else its only one; nothing when it cannot be read;
#  - cipi app create without --branch (_app_create_branch_pick): asked of the
#    repository before anything is written with the branch in it; main on
#    trust when the key cannot read it yet (branch_assumed), and the first
#    deploy asks again (_deploy_branch_resolve); an app whose branch somebody
#    chose is never changed;
#  - a branch that is not there: the branches that are, at create and edit
#    (_git_nobranch_say) and under "Deploy failed" (_deploy_branch_note) — the
#    log of the report, word for word;
#  - the panel: cipi/gui 4.14.2 comes with `cipi self-update`, as on every
#    update; no migration.
# sudo is a stub; git is this machine's. Run from repo root: bash tests/verify-5.23.2.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== Cipi 5.23.2 regression checks ==="

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 5.23.2 "$v" | sort -V | head -1)" == 5.23.2 ]] && pass "version.md >= 5.23.2" || fail "version.md"
grep -q '^## \[5.23.2\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 5.23.2" || fail "CHANGELOG"
entry=$(sed -n '/^## \[5.23.2\]/,/^## \[5.23.1\]/p' "${ROOT}/CHANGELOG.md")
grep -q 'cipi/gui 4.14.2' <<< "$entry" && grep -q 'cipi gui update' <<< "$entry" && pass "the entry names the panel's version, and the command that does not wait for the update" || fail "changelog entry"
for f in self-update.sh gui.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done

su=$(cat "${LIB}/self-update.sh")
grep -q 'if \[\[ -f "${CIPI_GUI_ROOT:-/opt/cipi/gui}/artisan" \]\] && \[\[ -f /opt/cipi/lib/gui.sh \]\]; then' <<< "$su" && grep -q '        if ! _gui_update_package; then' <<< "$su" \
    && pass "cipi self-update updates the panel's package where the panel is installed" || fail "self-update does not update cipi/gui"
grep -q 'warn "cipi/gui package update failed — continuing (run: cipi gui update)"' <<< "$su" && pass "…and a failure there does not stop the update of Cipi" || fail "a failed panel update stops self-update"
grep -q '^_gui_update_package() {' "${LIB}/gui.sh" && grep -q '        update) gui_update ;;' "${LIB}/gui.sh" && pass "cipi gui update is the same step, by hand" || fail "cipi gui update"
[[ ! -e "${LIB}/migrations/5.23.2.sh" ]] && pass "no migration: nothing on a server changes by itself" || fail "a migration 5.23.2 exists"
for f in git.sh app.sh deploy.sh common.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
command -v git >/dev/null 2>&1 || { echo "  (git not installed)"; exit 1; }

TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
B="${TMP}/bin"; mkdir -p "$B" "${TMP}/cfg" "${TMP}/log"
# The app is a directory, not a user: sudo runs the command as whoever runs the test.
printf '%s\n' '#!/bin/bash' 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done' 'exec "$@"' > "${B}/sudo"
chmod +x "${B}/sudo"
export CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
RUNC=$(printf 'set -euo pipefail\nRED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""\nsource "$CIPI_LIB/common.sh"\nsource "$CIPI_LIB/git.sh"\n')
G() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" G "${@:2}" 2>&1; }

# Repositories, as a Git host has them: bare, with the HEAD it would answer with.
R="${TMP}/repos"; mkdir -p "$R"
repo() {   # <name> <HEAD branch> <branch…> — a bare repository with those branches
    local name="$1" head="$2" b w="${TMP}/work-$1"; shift 2
    git init -q "$w"; printf 'x\n' > "$w/f"; git -C "$w" add f; git -C "$w" commit -q -m one
    git -C "$w" branch -m seed
    for b in "$@"; do git -C "$w" branch -q "$b" seed; done
    git clone -q --bare "$w" "$R/$name.git" 2>/dev/null
    git -C "$R/$name.git" branch -q -D seed 2>/dev/null || true
    git -C "$R/$name.git" symbolic-ref HEAD "refs/heads/${head}"
}
repo skeleton 0.x 0.x                       # laravel/rust: one branch, and it is the default
repo usual main main develop                # main, and it is the default
repo flow develop main develop staging      # main is there, the default is another
repo legacy master master hotfix            # no main: the default is master
repo single nowhere trunk                   # the host names no default; one branch
repo adrift nowhere alpha beta              # the host names no default; two branches
repo many b03 b01 b02 b03 b04 b05 b06 b07 b08 b09 b10 b11

echo "--- the branches of a repository, and its default"
q() { G 'git_remote_branches app "$1" && printf "%s|%s|" "$(paste -sd, - <<< "$GIT_REMOTE_BRANCHES")" "$GIT_REMOTE_DEFAULT"; p=$(git_branch_pick "${2-main}") && printf "%s" "$p" || printf "(none)"' "$@"; }
[[ "$(q "$R/skeleton.git")" == "0.x|0.x|0.x" ]] && pass "laravel/rust as it is — 0.x alone: no main, so its default, 0.x" || fail "skeleton: $(q "$R/skeleton.git")"
[[ "$(q "$R/usual.git")" == "develop,main|main|main" ]] && pass "a repository with main: main" || fail "usual: $(q "$R/usual.git")"
[[ "$(q "$R/flow.git")" == "develop,main,staging|develop|main" ]] && pass "main is there and the default is develop: main still — what Cipi deployed before is what it deploys now" || fail "flow: $(q "$R/flow.git")"
[[ "$(q "$R/legacy.git")" == "hotfix,master|master|master" ]] && pass "no main, default master: master" || fail "legacy: $(q "$R/legacy.git")"
[[ "$(q "$R/single.git")" == "trunk||trunk" ]] && pass "the host names no default and there is one branch: that one" || fail "single: $(q "$R/single.git")"
[[ "$(q "$R/adrift.git")" == "alpha,beta||(none)" ]] && pass "no default, two branches, no main: nothing is guessed" || fail "adrift: $(q "$R/adrift.git")"
[[ "$(q "$R/flow.git" staging)" == "develop,main,staging|develop|staging" ]] && pass "the branch asked for, when it is there, is the answer" || fail "wanted"
out=$(G 'git_remote_branches app "$1" && echo READ || echo "rc=1 [${GIT_REMOTE_BRANCHES}] [${GIT_REMOTE_DEFAULT}]"' "$R/missing.git")
[[ "$out" == "rc=1 [] []" ]] && pass "a repository that cannot be read: 1, and nothing is left from an earlier answer" || fail "unreadable: ${out}"
[[ "$(G 'git_remote_branches app "$1"; git_branches_shown' "$R/skeleton.git")" == "0.x (default)" && "$(G 'git_remote_branches app "$1"; git_branches_shown' "$R/flow.git")" == "develop (default), main, staging" ]] \
    && [[ "$(G 'git_remote_branches app "$1"; git_branches_shown' "$R/many.git")" == "b01, b02, b03 (default), b04, b05, b06, b07, b08 … and more" ]] && pass "on one line for a message: the default marked, eight at most" || fail "shown: $(G 'git_remote_branches app "$1"; git_branches_shown' "$R/many.git")"
git -C "$R/adrift.git" symbolic-ref HEAD 'refs/heads/alpha'
[[ "$(q "$R/adrift.git")" == "alpha,beta|alpha|alpha" ]] && pass "…and once the host does name one, it is used" || fail "adrift with a HEAD: $(q "$R/adrift.git")"

echo "--- a branch that is not there, said with the ones that are"
out=$(G 'rc=0; _git_ls_remote app "$1" main || rc=$?; echo "rc=${rc}"; git_verify_repo_access app "$1" main || true; echo "access=${GIT_REPO_ACCESS}"' "$R/skeleton.git")
grep -q '^rc=2$' <<< "$out" && grep -q "Repository reachable, but it has no branch 'main'" <<< "$out" && grep -q 'It has: 0.x (default)' <<< "$out" && grep -q '^access=nobranch$' <<< "$out" \
    && pass "cipi app create --branch=main / cipi app edit --branch=main on laravel/rust: no such branch — it has 0.x (default)" || fail "nobranch: ${out}"
grep -q 'Pick an existing one: cipi app edit app --branch=<name>' <<< "$out" && pass "…and the line the API reads its command from keeps its words" || fail "the API's line changed: ${out}"
out=$(G 'git_verify_repo_access app "$1" 0.x && echo "access=${GIT_REPO_ACCESS}"' "$R/skeleton.git")
grep -q "Repository reachable — branch '0.x' found" <<< "$out" && grep -q '^access=ok$' <<< "$out" && pass "the branch that is there: reachable, as before" || fail "ok: ${out}"

echo "--- cipi app create without --branch"
A() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n''vault_read() { echo "{}"; }; source "$CIPI_LIB/app.sh"; _app_create_branch_pick app "$1" main; echo "branch=${APP_BRANCH} assumed=${APP_BRANCH_ASSUMED}"' A "$@" 2>&1; }
out=$(A "$R/skeleton.git")
grep -q "The repository has no 'main' branch: this app deploys its default, '0.x'" <<< "$out" && grep -q '^branch=0.x assumed=false$' <<< "$out" \
    && pass "the report, as it would go now: laravel/rust and no branch given — the app is made on 0.x, and told so" || fail "create, skeleton: ${out}"
[[ "$(A "$R/usual.git")" == "branch=main assumed=false" && "$(A "$R/flow.git")" == "branch=main assumed=false" ]] && pass "a repository with main: main, and nothing to say" || fail "create, main: $(A "$R/flow.git")"
[[ "$(A "$R/adrift.git" | tail -n 1)" == "branch=alpha assumed=false" ]] && pass "no main: the repository's default" || fail "create, default: $(A "$R/adrift.git")"
[[ "$(A "$R/missing.git")" == "branch=main assumed=true" ]] && pass "a repository the key cannot read yet: main on trust, marked as assumed" || fail "create, unreadable: $(A "$R/missing.git")"
ac=$(cat "${LIB}/app.sh")      # app_create has JSON in it that closes a brace in the first column: the file, not the function
ln() { grep -n -m1 -F -- "$1" <<< "$ac" | cut -d: -f1; }
[[ -n "$(ln '_app_create_branch_pick "$app_user" "$repository" "$branch"')" ]] \
    && [[ "$(ln '_app_create_branch_pick "$app_user" "$repository" "$branch"')" -lt "$(ln 'git_verify_repo_access "$app_user" "$repository" "$branch"')" ]] \
    && [[ "$(ln 'git_verify_repo_access "$app_user" "$repository" "$branch"')" -lt "$(ln '--arg user "$app_user" --arg domain "$domain" --arg repo "$repository" --arg branch "$branch"')" ]] \
    && [[ "$(ln 'git_verify_repo_access "$app_user" "$repository" "$branch"')" -lt "$(ln '_create_deployer_config_from_template "rust" "$app_user" "$repository" "$branch" "$php_ver"')" ]] \
    && pass "asked before the branch is tested, saved and written into the recipe: one name everywhere" || fail "the order in app_create"
grep -q 'if \[\[ "$branch_given" == false \]\]; then' <<< "$ac" && grep -q '\[\[ -z "${ARG_branch:-}" || "${ARG_branch:-}" == "true" \]\] && { branch_given=false; branch="main"; }' <<< "$ac" \
    && pass "only where no --branch was given: a branch somebody names is the branch" || fail "branch_given"
grep -q "Branch\${NC} \[main, or the repository's default\]" <<< "$ac" && grep -q 'if \[\[ -n "$branch_typed" \]\]; then branch="$branch_typed"; branch_given=true; fi' <<< "$ac" \
    && pass "the wizard: Enter leaves it to the repository, a name typed is a choice" || fail "the wizard's question"
grep -q '\[\[ "$branch_assumed" == true && -n "$repository" \]\] && app_set_json "$app_user" branch_assumed true' <<< "$ac" && pass "an assumed branch is marked in the app's entry" || fail "branch_assumed is not saved"
grep -q "\[\[ \"\$(app_get \"\$app\" branch_assumed 2>/dev/null || true)\" == \"true\" \]\] && app_unset \"\$app\" branch_assumed" <<< "$(sed -n '/^app_branch_set() {/,/^}/p' "${LIB}/app.sh")" \
    && pass "cipi app edit --branch and cipi.yml's deploy.branch end the assumption: chosen is chosen" || fail "app_branch_set keeps branch_assumed"

echo "--- the first deploy of an app whose branch was assumed"
DR() {   # <apps.json> — runs _deploy_branch_resolve rust; prints what it said, what it set, and the entry afterwards
    printf '%s\n' "$1" > "${TMP}/apps.json"; : > "${TMP}/set.log"
    PATH="${B}:${PATH}" T="$TMP" bash -c "${RUNC}"$'\n''
        app_get() { jq -r --arg a "$1" --arg k "$2" ".[\$a][\$k] // empty" "$T/apps.json"; }
        app_unset() { jq --arg a "$1" --arg k "$2" "del(.[\$a][\$k])" "$T/apps.json" > "$T/apps.json.n" && mv "$T/apps.json.n" "$T/apps.json"; }
        app_branch_set() { echo "$1 $2" >> "$T/set.log"; jq --arg a "$1" --arg b "$2" ".[\$a].branch = \$b | del(.[\$a].branch_assumed)" "$T/apps.json" > "$T/apps.json.n" && mv "$T/apps.json.n" "$T/apps.json"; }
        log_action() { :; }
        eval "$(sed -n "/^_deploy_branch_resolve() {/,/^}/p" "$CIPI_LIB/deploy.sh")"
        _deploy_branch_resolve rust; echo "rc=$?"' 2>&1
    echo "set=$(paste -sd';' - < "${TMP}/set.log") entry=$(jq -c '.rust | {branch, branch_assumed}' "${TMP}/apps.json")"
}
out=$(DR "{\"rust\":{\"repository\":\"$R/skeleton.git\",\"branch\":\"main\",\"branch_assumed\":true}}")
grep -q "The repository has no 'main' branch: 'rust' deploys its default, '0.x'" <<< "$out" && grep -q '^set=rust 0.x entry={"branch":"0.x","branch_assumed":null}$' <<< "$out" && grep -q '^rc=0$' <<< "$out" \
    && pass "made before the key was on the repository, no branch given: the deploy takes 0.x, says so, and the app is on 0.x from then on" || fail "resolve, skeleton: ${out}"
out=$(DR "{\"rust\":{\"repository\":\"$R/usual.git\",\"branch\":\"main\",\"branch_assumed\":true}}")
grep -q '^set= entry={"branch":"main","branch_assumed":null}$' <<< "$out" && ! grep -q 'deploys its default' <<< "$out" && pass "the repository has main: nothing changes, nothing is said, and it is not asked again" || fail "resolve, main: ${out}"
out=$(DR "{\"rust\":{\"repository\":\"$R/missing.git\",\"branch\":\"main\",\"branch_assumed\":true}}")
grep -q '^set= entry={"branch":"main","branch_assumed":true}$' <<< "$out" && grep -q '^rc=0$' <<< "$out" && pass "still not readable: left as it is for the next deploy — this one says why it cannot clone" || fail "resolve, unreadable: ${out}"
out=$(DR "{\"rust\":{\"repository\":\"$R/skeleton.git\",\"branch\":\"main\"}}")
grep -q '^set= entry={"branch":"main","branch_assumed":null}$' <<< "$out" && ! grep -q 'default' <<< "$out" && pass "a branch somebody chose (--branch=main, the panel before 4.14.2) is never changed by a deploy" || fail "resolve, chosen: ${out}"
out=$(DR "{\"rust\":{\"repository\":\"$R/adrift.git\",\"branch\":\"main\",\"branch_assumed\":true}}")
git -C "$R/adrift.git" symbolic-ref HEAD refs/heads/nowhere
out2=$(DR "{\"rust\":{\"repository\":\"$R/adrift.git\",\"branch\":\"main\",\"branch_assumed\":true}}")
grep -q '^set=rust alpha ' <<< "$out" && grep -q '^set= entry={"branch":"main","branch_assumed":null}$' <<< "$out2" && pass "no main: the default — and where the repository names none among several, nothing is guessed" || fail "resolve, default/none: ${out} / ${out2}"
dr=$(sed -n '/^_deploy_run() {/,/^}/p' "${LIB}/deploy.sh")
[[ "$(grep -n -m1 '_deploy_branch_resolve "$app"' <<< "$dr" | cut -d: -f1)" -lt "$(grep -n -m1 'branch_disp=$(app_get "$app" branch)' <<< "$dr" | cut -d: -f1)" ]] \
    && pass "before the deploy reads the branch: its log and Deployer have the one that was found" || fail "_deploy_run does not resolve first"

echo "--- a deploy of a branch that is not there"
mkdir -p "${TMP}/home/rust/.dep"; git clone -q --mirror "$R/skeleton.git" "${TMP}/home/rust/.dep/repo"
mkdir -p "${TMP}/home/shop/.dep"; git clone -q --mirror "$R/flow.git" "${TMP}/home/shop/.dep/repo"
DN() {   # <app> <branch of the app> <log>
    PATH="${B}:${PATH}" T="$TMP" bash -c "${RUNC}"$'\n''
        app_get() { [[ "$2" == branch ]] && echo "$BR"; }
        eval "$(sed -n "/^_deploy_branch_note() {/,/^}/p" "$CIPI_LIB/deploy.sh" | sed "s|\"/home/|\"$T/home/|")"
        _deploy_branch_note "$1" "$2"; echo "rc=$?"' _ "$1" "$3" 2>&1
}
# The log of the report.
cat > "${TMP}/rust.log" <<'LOG'
[2026-12-02 08:25:52] ===== deploy start  app=rust trigger=panel branch=main from-release=none =====
[2026-12-02 08:25:52] task deploy:info
[2026-12-02 08:25:53] [localhost] info deploying rust to localhost (release 1)
[2026-12-02 08:25:54] task deploy:update_code
[2026-12-02 08:25:57] [localhost]  error  in update_code.php on line 123:
[2026-12-02 08:25:57] [localhost] run cd /home/rust/.dep/repo && (/usr/bin/git archive main | tar -x -f - -C /home/rust/releases/1 2>&1)
[2026-12-02 08:25:57] [localhost] err fatal: not a valid object name: main
[2026-12-02 08:25:57] [localhost] tar: This does not look like a tar archive
[2026-12-02 08:25:57] [localhost] tar: Exiting with failure status due to previous errors
[2026-12-02 08:25:57] [localhost] exit code 2 (Misuse of shell builtins)
[2026-12-02 08:25:57] task deploy:failed
LOG
out=$(BR=main DN rust main "${TMP}/rust.log")
grep -q "The repository has no branch 'main'. It has: 0.x (default)" <<< "$out" && grep -q 'Point the app at one, then deploy again: cipi app edit rust --branch=0.x' <<< "$out" \
    && pass "the report: under \"Deploy failed\", what the repository has and the command with the name in it" || fail "branch note: ${out}"
printf '%s\n' '[2026-12-02 09:00:00] ===== deploy start  app=shop trigger=cli branch=release from-release=4 =====' "[2026-12-02 09:00:03] [localhost] err fatal: couldn't find remote ref refs/heads/release" > "${TMP}/shop.log"
out=$(BR=release DN shop release "${TMP}/shop.log")
grep -q "The repository has no branch 'release'. It has: develop (default), main, staging" <<< "$out" && grep -q 'cipi app edit shop --branch=develop' <<< "$out" && pass "git's other wording, several branches: all named, the default in the command" || fail "branch note, fetch: ${out}"
printf '%s\n' '[2026-12-02 09:10:00] ===== deploy start  app=shop trigger=cli branch=main from-release=4 =====' '[2026-12-02 09:10:03] [localhost] err fatal: not a valid object name: v9.9.9' >> "${TMP}/shop.log"
[[ "$(BR=main DN shop main "${TMP}/shop.log")" == "rc=0" ]] && pass "a tag or a commit that is not there is not the app's branch: no such line" || fail "branch note, a tag"
printf '%s\n' '[2026-12-02 09:20:00] ===== deploy start  app=rust trigger=cli branch=0.x from-release=none =====' '[2026-12-02 09:31:00] [localhost] err database connection `postgres` uses an unsupported or disabled driver' >> "${TMP}/rust.log"
[[ "$(BR=0.x DN rust 0.x "${TMP}/rust.log")" == "rc=0" ]] && pass "a later run that failed for another reason gets no such line" || fail "branch note, later run"
mkdir -p "${TMP}/home/bare"; printf '%s\n' '[2026-12-02 09:40:00] ===== deploy start  app=bare trigger=cli branch=main from-release=none =====' '[2026-12-02 09:40:03] [localhost] err fatal: not a valid object name: main' > "${TMP}/bare.log"
out=$(BR=main DN bare main "${TMP}/bare.log")
grep -q "The repository has no branch 'main'\.$" <<< "$out" && grep -q 'cipi app edit bare --branch=<name>' <<< "$out" && pass "no copy of the repository to read the branches from: said without them" || fail "branch note, no mirror: ${out}"
grep -q '_deploy_branch_note "$app" "$lf"' "${LIB}/deploy.sh" && pass "cipi deploy says it under \"Deploy failed\"" || fail "deploy.sh does not call the note"
grep -q 'without it: main when the repository has one, else the branch the' "${ROOT}/cipi" && pass "cipi help app says what no --branch means" || fail "help"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
