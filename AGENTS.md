<!-- cipi-template: the same file is in every Cipi repository, kept in sync by the maintainers. -->

# AGENTS.md — Cipi core

Instructions for AI coding agents (Claude Code, Cursor, Copilot…) and for people working on **[cipi-sh/cipi](https://github.com/cipi-sh/cipi)**. Read it before changing anything here.

## This repository

**Cipi core** — The server: installer (setup.sh), the `cipi` CLI, its libraries, migrations and helpers. Everything else talks to it.

| | |
| --- | --- |
| Stack | Bash (lib/*.sh), Python 3 helpers (lib/*.py), PHP Deployer recipes (lib/deployer), a Go WAF daemon (lib/waf), Node (lib/optimizer) |
| Default branch | `master` — branch from it, open pull requests against it, never push to it |
| Release | A release is a pull request into `master` that runs `python3 .github/scripts/changelog.py release X.Y.Z`: on merge, the release workflow tags `X.Y.Z`, and `latest` moves to it by itself when `ci` is green on that commit: every server installs `latest` at night. |
| Tests | [Run the tests](#run-the-tests) |

It is one of the ten repositories of the Cipi ecosystem: [cipi](https://github.com/cipi-sh/cipi) (the core), [website](https://github.com/cipi-sh/website), [api](https://github.com/cipi-sh/api), [gui](https://github.com/cipi-sh/gui), [cli](https://github.com/cipi-sh/cli), [sdk](https://github.com/cipi-sh/sdk), [cache-wp](https://github.com/cipi-sh/cache-wp), [cache-php](https://github.com/cipi-sh/cache-php), [agent](https://github.com/cipi-sh/agent), [whmcs](https://github.com/cipi-sh/whmcs). The core is the source of truth: the API calls `sudo cipi …`; the panel, the SDK, cipi-cli and WHMCS call the API; the website documents all of it.

## Principles every change respects

1. **The server is the user's.** No telemetry, nothing phones home, no account.
2. **Native, not containers.** Apps run on Ubuntu packages, isolated by Linux users.
3. **Every app in its own cell.** Never weaken isolation for convenience.
4. **Nothing changes by updating.** New features are opt-in; a behaviour change is a fix or is announced.
5. **Safe by default, explicit when destructive.** `--yes` or a confirmation; no questions without a terminal.
6. **The panel reaches only as far as a panel should.** Shell-only operations stay shell-only.

## How to work

- **Read first**: the files you change, the code around them, the tests of that area, and the latest entries of the changelog.
- **Match the code around you**: same style, same helpers, comments that explain *why* with the history that made the code necessary.
- **Test**: every change in behaviour has a test; a bug fix starts with a test that fails. Run the tests (below) and paste the result in the pull request.
- **Stay in scope**: change what the issue asks; report other problems separately.
- **Branches**: `feature/<issue>-<name>`, `fix/<issue>-<name>` or `fix/<version>`, `docs/…`, `ci/…`, `deps/…`, `refactor/…`, `test/…`, `security/…`, `version-X.Y.Z`. Never a branch named after a tool (`claude/…`, `copilot/…`).
- **Commit messages and pull request titles**: `<version or area>: <what changed for the user> (#issue)`, 100 characters at most, no `feat:`/`fix:` prefix, no period, no emoji, a blank line before the body: `Shield: the WAF's events by path (--path=)`, `6.0.1: cipi mailer check and cipi disk no longer seem to hang`. Check them with `python3 .github/scripts/pr_policy.py range origin/master..HEAD`.
- **No AI attribution, anywhere.** Never add `Co-authored-by:` or any other trailer for an AI tool, a "Generated with/by …" line, a robot emoji, or a tool's name or address as author or committer, in commits, pull requests, issues, comments or code. The person who asked for the change signs it. If a tool adds such a line by itself, remove it before you push; the `pr-policy` check refuses it.
- **The changelog**: a change to the code adds its entry to `CHANGELOG.md`, where there is one, under `## [Unreleased]` at the top (write the heading if it is not there). Never a version: the release does that.
- **Never** push to `master` (only pull requests reach it, with `ci` and `pr-policy` green), tag (the release workflow does), publish a release, or run anything against a real server you were not given for that purpose.
- **Never** put secrets (tokens, `.env` values, keys) in code, tests, logs, issues or pull requests. Never invent facts, output, issue numbers or CVE identifiers.

## Run the tests

```bash
bash .github/scripts/run-tests.sh      # the whole suite, as CI runs it; one file: bash tests/verify-<topic>.sh
```

## Voice

Everything is in **English**: code, comments, messages, docs, commits, pull requests. Plain and concrete: short sentences, the user's point of view, the command to type, numbers over adjectives ("in 4 s where it took 13"). British spelling in prose (*behaviour*, *colour*, *licence*). *Cipi* with a capital in sentences, `cipi` for the command, never *CIPI*. No hype words (*seamless, robust, powerful, leverage*), no exclamation marks, no emoji.

## Rules of the core

### Branches and releases

- Develop on **`master`**. **`latest`** is what every server installs at night (`cipi self-update`, 03:50) and every new install clones. Only pull requests reach `master`, with `ci` and `pr-policy` green. `latest` moves by itself to each release, when `ci` is green on the commit its tag names (`.github/workflows/latest.yml`): nobody pushes to it, and a pull request into it (**from `master` only**) is for when that fails. Contributors never target `latest` or `3.x`.
- The API and the panel follow the same rule: a server installs a release of theirs (Packagist's for cipi/api, the highest tag `X.Y.Z` of cipi/gui), never a branch.
- `master` can be released at any time: merge finished work only, off until the user turns it on.
- A release is a pull request into `master` that runs `python3 .github/scripts/changelog.py release X.Y.Z` (it dates the changelog's section and writes `version.md`). Merging it makes the tag and the GitHub release and, once `ci` is green on that commit, moves `latest`: servers have it the same night. Maintainers do it; contributors don't touch `version.md`.
- CI runs the whole suite in four parts (`.github/scripts/run-tests.sh`). `tests/known-failures.txt` lists the checks that already failed when CI started; CI fails on any other. Never add a line to it to get a pull request through: fix the test or the code.

### Bash

- `#!/bin/bash` and a `#####` header block. Entry points: `set -euo pipefail`. 4 spaces. `snake_case`; private helpers start with `_` and the module's prefix.
- Use `lib/common.sh`: `step`/`info`/`success`/`warn`/`error` for output; `parse_args` (flags → `ARG_<name>`); `validate_*`; `confirm`/`read_input`; `app_get`/`app_set`/`app_save` for `apps.json` (never `sed` it); `_cipi_run_timed <secs>` around anything that can hang; `log_action`; `reload_nginx` (tests the config first).
- **No questions without a terminal**: the panel runs `sudo -n cipi …` with no TTY. Every input is also a flag; installs and destructive actions need `--yes`.
- `--json` on anything a program reads; keys never renamed.
- Validate config before loading it (`nginx -t`, `visudo -c`); on failure put the old file back. Explicit `chmod`/`chown` after every write, never the umask. Never follow a symlink you did not create.
- Ubuntu 24.04 and 26.04, Debian 13: what differs is asked to `cipi_os_id` (`lib/distro.sh`); `sudo-rs` (25.10+) accepts `*` only as the last argument of a sudoers line.
- Python helpers: standard library only. No new system dependency outside the closed `cipi package` catalog.
- A new command also needs: help (`show_help_topic` in `cipi`), completion (`lib/completion.sh`), and a line in `lib/cipi-api-sudoers.sh` **only if** the panel may run it (with a dated comment at the top of that file).
- `bash -n` and `shellcheck -x` on every file you touched.

### Tests (`tests/verify-*.sh`)

- One file per topic (`verify-shield.sh`): add your checks to the one of your area, or start one. The `verify-X.Y.Z.sh` files are the releases of the past. Plain Bash: `pass`/`fail` counters, a temp dir under `/tmp` removed by a trap, stubs in `tests/fixtures/`, no root, no network, run from the repository root, `=== N passed, M failed ===`, non-zero exit on failure.
- The whole suite before a pull request, as CI runs it: `bash .github/scripts/run-tests.sh` (new failures only; `tests/known-failures.txt` lists the old ones).

### Migrations (`lib/migrations/X.Y.Z.sh`)

- Needed whenever a server installed before the release would be wrong after it. The file is named after the release that ships it: the issue says which. If it is there already, add your step to it. `self-update` runs, in version order, every migration newer than the server's recorded version, as root.
- Header (what, why, issue) → `set -uo pipefail` → `echo "Migration X.Y.Z — …"` → the work → `echo "Migration X.Y.Z complete"` → `exit 0`.
- **Idempotent** (a second run changes nothing), **tolerant** (no feature, no file: nothing to do), **careful** (check before changing, never follow links, validate before reload). Exit non-zero only when the update must not be recorded.
- Tested from the old state, twice, and on the edge cases.

### Changelog

For operators. Each entry starts with a bold lead that says what changed or what was broken, as the user saw it; then the cause, what Cipi does now, what happens on update. A `### Tests` section lists the new tests with their counts. Issues (`#651`) and contributors credited.

## Definition of done

- [ ] Linked to an issue (unless a small fix).
- [ ] Tests added; the whole suite passes as before.
- [ ] User-facing text in the project's voice; docs updated or a website issue opened.
- [ ] What existing users see on update is described in the pull request.
- [ ] No secrets, no new dependency without a reason.

Security problems: never in a public issue — [private vulnerability reporting](https://github.com/cipi-sh/cipi/security/advisories/new).
