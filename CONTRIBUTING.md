<!-- cipi-template: the same file is in every Cipi repository, kept in sync by the maintainers. -->

# Contributing to Cipi core

Thanks for wanting to help. Cipi core is part of [Cipi](https://cipi.sh), the self-hosted deploy platform for Laravel and PHP: free, MIT licensed, made in Italy since 2019. This page says how to report a problem, propose an idea and send a change, so that your time is well spent.

**cipi** — The server: installer (setup.sh), the `cipi` CLI, its libraries, migrations and helpers. Everything else talks to it.

## Report a bug

Open an issue with the **Bug report** form. The most useful reports have the Cipi version (`sudo cipi version`), the Ubuntu or Debian version, the exact commands, what you saw and what you expected, and the log lines from that time — **without passwords, tokens, keys or `.env` values**.

Not sure which repository? Report it in [cipi-sh/cipi](https://github.com/cipi-sh/cipi/issues): we will move it if needed.

## Report a vulnerability

**Never in a public issue.** Use [private vulnerability reporting](https://github.com/cipi-sh/cipi/security/advisories/new): only the maintainers see it, and we work on the fix with you there. Our [security policy](https://github.com/cipi-sh/cipi/security/policy) says what happens next.

## Propose a feature

Open an issue with the **Feature request** form. Start from the problem you have, not the solution. Cipi stays self-hosted (nothing phones home), native (apps don't run in containers), isolated (every app in its own cell), safe by default and opt-in (an update never changes what a running app does): ideas that fit are the ones that get built. For anything large, wait for a maintainer's answer before writing code.

## Ask a question

Read [the docs and guides](https://cipi.sh/help) first. If they don't answer it, use the **Question** form: we will answer, and fix the docs. The [Telegram channel](https://t.me/cipicloud) is for announcements, not support.

## Send a pull request

1. For anything bigger than a small fix, open or find an issue first and say you are working on it.
2. Fork, then branch from **`master`** (see the names below).
3. Make the change. Follow the code around it: same style, same helpers, comments that explain *why*.
4. Add a test that fails without your change, and run the tests:

   ```bash
   bash .github/scripts/run-tests.sh      # the whole suite, as CI runs it; one file: bash tests/verify-<topic>.sh
   ```

5. Open the pull request against `master` and fill the template. Say how you tested it.

In the core, read `lib/common.sh` before you write: output, arguments, questions, `apps.json` and timeouts all have a helper there. A command the panel may run must never ask a question (the panel has no terminal): every input is also a flag. If servers that update need something changed, add a migration in `lib/migrations/` (a maintainer can help with that).

Nothing reaches `master` except through a pull request that a maintainer merges, with the checks green: **`ci`** (the tests) and **`pr-policy`** (the rules below). Nobody pushes to it directly, maintainers included.

### Branches

`feature/<issue>-<short-name>`, `fix/<issue>-<short-name>` or `fix/<version>`, `docs/<short-name>`, `ci/<short-name>`, `deps/<short-name>`, `refactor/<short-name>`, `test/<short-name>`, `security/<short-name>`; `version-X.Y.Z` for a release. Lower case, digits, `.`, `_` and `-`. In a fork, any name will do.

### Commit messages and pull request titles

```
<version or area>: <what changed, for the people who use it> (#issue)

Why it was needed and how it works now, wrapped at about 72 characters.
What a user or a server sees on update.

Closes #123
```

- The subject starts with the version (`6.0.3:`) or the area (`Shield:`, `cipi db pitr:`, `README:`), then says what changed in plain words. 100 characters at most, no period at the end, no emoji.
- No change type: not `feat:`, `fix:`, `chore:`, `Fix:`. Say what was fixed instead.
- A blank line after the subject, then the body. Nothing left behind: squash `fixup!` and `WIP` commits before the pull request is merged.
- Examples: `6.0.3: the orphan sweep removes only app users (#653)` · `Shield: the WAF's events by path (--path=)` · `cipi-cli: say what --to is for a point-in-time recovery`.

### People, not tools

Commits, pull requests, issues, comments and code are signed by the person who is responsible for them. **No AI attribution anywhere**: no `Co-authored-by:` trailer for an AI tool, no "Generated with/by …" line, no robot emoji, no tool as the author or committer, no branch named after a tool. Use any tool you like to write the change; you answer for it, so you sign it. `pr-policy` refuses a pull request that has any of these.

### The changelog

Where the repository has a `CHANGELOG.md`, a pull request that changes the code adds its entry under `## [Unreleased]`, at the top (write the heading if it is not there), in the words of the people who use it. Don't change the version: a maintainer does that at release. Documentation, tests and CI need no entry; a maintainer can label a pull request `no-changelog` when nobody using it would notice the change.

### Check before you push

```bash
python3 .github/scripts/pr_policy.py range origin/master..HEAD
```

Or check every commit as you make it:

```bash
printf '#!/bin/sh\nexec python3 .github/scripts/pr_policy.py commit-msg "$1"\n' > .git/hooks/commit-msg && chmod +x .git/hooks/commit-msg
```

### What we look for

- It does one thing, and it does what it says on Ubuntu 24.04 and 26.04 and on Debian 13 (where that applies).
- Existing servers and existing users are not surprised: behaviour changes are opt-in or clearly a fix.
- Messages and docs are in plain English: short sentences, the command to type, no hype.
- No secrets, no telemetry, no new dependency without a reason.

A maintainer answers every pull request, usually within a few working days, and credits you by name in the changelog.

## Code of conduct

Be kind and assume good intent. Harassment or personal attacks are not tolerated in issues, pull requests or any Cipi channel; maintainers will remove such content and block its author.

## Licence

By contributing you agree that your contribution is licensed under the MIT licence of this repository.
