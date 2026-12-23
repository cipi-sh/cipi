#!/usr/bin/env python3
# cipi-template: the same file is in every Cipi repository, kept in sync by the maintainers.
"""The rules of CONTRIBUTING.md that a machine can check.

    # a commit message, from a git hook (.git/hooks/commit-msg: exec python3 .github/scripts/pr_policy.py commit-msg "$1")
    python3 .github/scripts/pr_policy.py commit-msg .git/COMMIT_EDITMSG

    # the commits of a branch, before you push it
    python3 .github/scripts/pr_policy.py range origin/main..HEAD

    # one title
    python3 .github/scripts/pr_policy.py subject "cipi disk: measure a few apps at a time"

    # a pull request, in GitHub Actions (.github/workflows/pr-policy.yml)
    python3 .github/scripts/pr_policy.py pr

What it checks:

- titles and commit subjects: "<version or area>: <what changed>", 100 characters
  at most, no type prefix (feat:, fix:…), no trailing period, no emoji, no WIP or
  fixup! left behind;
- no AI attribution anywhere: no Co-authored-by or other trailer naming an AI
  tool, no "Generated with/by …" line, no author or committer that is an AI tool;
- the branch name, for branches of this repository: feature/, fix/, docs/, ci/,
  deps/, refactor/, test/ or security/ and a lower-case name, or version-X.Y.Z;
- the source of a release branch: a pull request into a branch of
  POLICY_RELEASE_FROM ("latest=master") comes from that branch of this repository;
- the changelog: a pull request into the default branch that changes code also
  changes POLICY_CHANGELOG, unless it has the no-changelog label.

Standard library only. The settings come from the environment (see pr-policy.yml).
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import unicodedata
import urllib.error
import urllib.request

MAX_SUBJECT = 100

# "<scope>: <summary>". The scope is a version ("6.0.3", "6.0.3 shield") or an
# area as the project names it ("Shield", "cipi db pitr", "WAF/Shield", "API").
SCOPE_VERSION = r"\d+\.\d+(?:\.\d+)?(?: [A-Za-z][A-Za-z0-9 ._/|+-]{0,38})?"
SCOPE_AREA = r"[A-Za-z][A-Za-z0-9 ._/|+-]{0,38}[A-Za-z0-9.]|[A-Za-z]"
SUBJECT = re.compile(rf"^(?:{SCOPE_VERSION}|{SCOPE_AREA}): \S.*\S$")
# A change type is not a scope: "fix:", "feat(api)!:", "Fix:". (Docs, Tests, CI
# and Build are areas when they start with a capital.)
TYPE_PREFIX = re.compile(
    r"^(?:(?:feat|feature|fix|bugfix|hotfix|chore|docs|doc|refactor|test|tests|ci|build|perf|style|revert|wip)"
    r"(?:\([^)]*\))?!?|(?:Feat|Feature|Fix|Fixes|Fixed|Bugfix|Hotfix|Chore|Refactor|WIP|Wip)(?:\([^)]*\))?!?)\s*:")
LEFT_BEHIND = re.compile(r"^(?:fixup!|squash!|amend!|wip\b|\[wip\])", re.IGNORECASE)
GENERATED = re.compile(r"^(?:Merge (?:pull request #\d+|branch |remote-tracking branch )|Revert \".+\"$)")

# AI tools, as they sign their work. Names of people are never matched: a
# trailer is refused for the tool's own name or address, not for a word in it.
AI_TOOL = (r"claude(?: code)?|anthropic|chat ?gpt|openai|gpt-?\d[\w.-]*|(?:github )?copilot|gemini|codex|"
           r"cursor(?: ?agent)?|codeium|windsurf|aider|tabnine|amazon q|codewhisperer|devin ai")
AI_ANY = rf"(?:{AI_TOOL}|an? (?:ai|llm)|ai|llm|artificial intelligence)"
AI_NAME = re.compile(rf"^(?:{AI_TOOL}|devin|claude[\w -]*)(?: \[bot\]|\[bot\])?$", re.IGNORECASE)
AI_EMAIL = re.compile(
    r"@(?:anthropic\.com|openai\.com|cursor\.com|devin\.ai|codeium\.com|tabnine\.com)$"
    r"|^(?:\d+\+)?(?:copilot|copilot-swe-agent|devin-ai-integration|claude|chatgpt-codex-connector)(?:\[bot\])?@",
    re.IGNORECASE)
AI_LOGIN = re.compile(r"^(?:copilot(?:-swe-agent)?|devin-ai-integration|cursor|claude|chatgpt-codex-connector)(?:\[bot\])?$",
                      re.IGNORECASE)
TRAILER = re.compile(r"^(?:co-?authored-?by|generated-?by|assisted-?by|authored-?by|signed-?off-?by|helped-?by|"
                     r"made-?with|reviewed-?by)\s*:\s*(.+)$", re.IGNORECASE | re.MULTILINE)
AI_SESSION_TRAILER = re.compile(r"^(?:claude|copilot|cursor|codex|devin|aider)-[\w-]+\s*:", re.IGNORECASE | re.MULTILINE)
AI_CREDIT = re.compile(
    rf"\b(?:generated|written|created|authored|produced|drafted|built|made|co-?authored|assisted)"
    rf"\s+(?:with|by|using|via)\s+(?:the\s+help\s+of\s+)?\[?{AI_ANY}\b",
    re.IGNORECASE)
AI_URL = re.compile(r"claude\.ai/code|noreply@anthropic\.com|chatgpt\.com/codex", re.IGNORECASE)
ROBOT = "\U0001F916"

BRANCH = re.compile(r"^(?:(?:feature|fix|docs|ci|deps|refactor|test|security)/[a-z0-9](?:[a-z0-9._-]*[a-z0-9])?|version-\d+\.\d+\.\d+|dependabot/.+)$")
AI_BRANCH = re.compile(r"^(?:claude|copilot|codex|cursor|devin|ai)[/-]", re.IGNORECASE)

WARNINGS: list[str] = []

DEFAULT_EXEMPT = r"^(?:\.github/|docs/|tests?/|LICENSE|\.gitignore$|\.gitattributes$|\.editorconfig$|[^/]+\.md$)"

def is_emoji(ch: str) -> bool:
    cp = ord(ch)
    return (0x1F000 <= cp <= 0x1FAFF or 0x2600 <= cp <= 0x27BF or 0x2B00 <= cp <= 0x2BFF
            or cp in (0x200D, 0xFE0F) or unicodedata.category(ch) == "So" and cp > 0x2000 and cp not in (0x2014, 0x2192, 0x00B7))

def check_subject(subject: str, what: str = "subject") -> list[str]:
    """The problems of a title or a commit subject; none for a generated merge or revert."""
    s = subject.rstrip("\n")
    if not s.strip():
        return [f"the {what} is empty"]
    if GENERATED.match(s):
        return []
    problems = []
    if LEFT_BEHIND.match(s):
        problems.append(f"the {what} starts with {s.split()[0]!r}: squash it before the pull request is merged")
    if TYPE_PREFIX.match(s):
        problems.append(f"the {what} starts with a change type ({s.split(':')[0]}:): start with the version or the area instead, "
                        "e.g. \"6.0.3: …\" or \"cipi disk: …\"")
    elif not SUBJECT.match(s):
        problems.append(f"the {what} is not \"<version or area>: <what changed>\", e.g. \"6.0.3: the sweep removes only app users\"")
    if len(s) > MAX_SUBJECT:
        problems.append(f"the {what} has {len(s)} characters, {MAX_SUBJECT} at most: put the details in the description")
    if s.rstrip().endswith("."):
        problems.append(f"the {what} ends with a period")
    if s != s.strip():
        problems.append(f"the {what} starts or ends with a space")
    if any(is_emoji(ch) for ch in s):
        problems.append(f"the {what} has an emoji")
    return problems

def is_ai(name: str, email: str, login: str | None = None) -> bool:
    return bool(AI_NAME.match((name or "").strip()) or AI_EMAIL.search((email or "").strip())
                or (login and AI_LOGIN.match(login)))

def check_attribution(text: str, what: str) -> list[str]:
    """AI attribution in a commit message, a title or a description."""
    problems = []
    for m in TRAILER.finditer(text):
        value = m.group(1).strip()
        who = re.match(r"^(.*?)\s*<([^>]*)>", value)
        name, email = (who.group(1), who.group(2)) if who else (value, "")
        if is_ai(name, email) or re.search(rf"\b(?:{AI_TOOL})\b", value, re.IGNORECASE):
            problems.append(f"the {what} has a trailer that credits an AI tool: {m.group(0).strip()[:80]!r}")
    for rx, label in ((AI_SESSION_TRAILER, "a trailer of an AI tool's session"),
                      (AI_CREDIT, "a line that credits an AI tool"),
                      (AI_URL, "a link or address of an AI tool")):
        m = rx.search(text)
        if m:
            problems.append(f"the {what} has {label}: {m.group(0).strip()[:80]!r}")
    if ROBOT in text:
        problems.append(f"the {what} has the robot emoji of AI attribution")
    return problems

def check_person(name: str, email: str, login: str | None, role: str) -> list[str]:
    if is_ai(name, email, login):
        return [f"the {role} is an AI tool ({name} <{email}>): commit as the person responsible for the change"]
    return []

def check_message(message: str, what: str = "commit") -> list[str]:
    subject = message.split("\n", 1)[0]
    problems = check_subject(subject, f"{what} subject")
    if GENERATED.match(subject):
        return problems
    lines = message.split("\n")
    if len(lines) > 1 and lines[1].strip():
        problems.append(f"the {what} message needs a blank line after the subject")
    return problems + check_attribution(message, f"{what} message")

def check_branch(head: str, base: str, release_from: dict[str, str], same_repo: bool) -> list[str]:
    problems = []
    if base in release_from:
        source = release_from[base]
        if head != source or not same_repo:
            problems.append(f"a pull request into {base} comes from {source} of this repository only, not from {head}")
        return problems
    if not same_repo:
        return problems
    if AI_BRANCH.match(head):
        problems.append(f"the branch {head!r} is named after an AI tool: rename it (feature/…, fix/…)")
    elif head in release_from.values():
        problems.append(f"{head} is merged only into {', '.join(b for b, s in release_from.items() if s == head)}")
    elif not BRANCH.match(head):
        problems.append(f"the branch {head!r} is not feature/<issue>-<name>, fix/<issue>-<name>, fix/<version>, "
                        "docs/…, ci/…, deps/…, refactor/…, test/…, security/… or version-X.Y.Z (lower case)")
    return problems

def check_changelog(files: list[str], changelog: str, exempt: str, labels: list[str]) -> list[str]:
    if not changelog or "no-changelog" in labels:
        return []
    rx = re.compile(exempt)
    code = [f for f in files if f != changelog and not rx.search(f)]
    if code and changelog not in files:
        return [f"the code changes ({', '.join(code[:3])}{'…' if len(code) > 3 else ''}) but {changelog} does not: "
                f"add an entry, or a maintainer adds the no-changelog label if nobody using it would notice"]
    return []

def parse_release_from(value: str) -> dict[str, str]:
    out = {}
    for pair in filter(None, (p.strip() for p in value.split(","))):
        base, _, source = pair.partition("=")
        if base and source:
            out[base.strip()] = source.strip()
    return out

# --- GitHub ----------------------------------------------------------------

def gh(path: str):
    url = path if path.startswith("http") else f"{os.environ.get('GITHUB_API_URL', 'https://api.github.com')}{path}"
    req = urllib.request.Request(url, headers={
        "Authorization": f"Bearer {os.environ['GH_TOKEN']}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "cipi-pr-policy",
    })
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)

def gh_pages(path: str, limit: int = 30):
    out = []
    for page in range(1, limit + 1):
        sep = "&" if "?" in path else "?"
        batch = gh(f"{path}{sep}per_page=100&page={page}")
        out.extend(batch)
        if len(batch) < 100:
            break
    return out

def check_pr() -> list[str]:
    repo = os.environ["GITHUB_REPOSITORY"]
    with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as f:
        event = json.load(f)
    number = event["pull_request"]["number"]
    pr = gh(f"/repos/{repo}/pulls/{number}")  # now, not as it was when the run started
    base, head = pr["base"]["ref"], pr["head"]["ref"]
    same_repo = (pr["head"].get("repo") or {}).get("full_name") == repo
    default = pr["base"]["repo"]["default_branch"]
    release_from = parse_release_from(os.environ.get("POLICY_RELEASE_FROM", ""))
    labels = [lbl["name"] for lbl in pr.get("labels", [])]

    problems = []
    problems += check_subject(pr["title"], "title")
    problems += check_attribution(pr["title"] + "\n" + (pr.get("body") or ""), "pull request")
    problems += check_branch(head, base, release_from, same_repo)

    # Commits that reach a release branch were checked on their way into the
    # branch they come from; the rest are checked one by one. A fork's commits
    # are squashed by the maintainer under a title in the format, so their
    # subjects only warn; AI attribution is refused from anyone.
    if base not in release_from:
        for c in gh_pages(f"/repos/{repo}/pulls/{number}/commits", limit=3):
            sha = c["sha"][:7]
            commit = c["commit"]
            if len(c.get("parents", [])) > 1:
                continue
            subject_problems = check_message(commit["message"], "commit")
            attribution = check_attribution(commit["message"], "commit message")
            for p in subject_problems:
                if p in attribution or same_repo:
                    problems.append(f"{sha}: {p}")
                else:
                    WARNINGS.append(f"{sha}: {p} (the maintainer squashes it under a title in the format)")
            for role, who, login in (("author", commit["author"], (c.get("author") or {}).get("login")),
                                     ("committer", commit["committer"], (c.get("committer") or {}).get("login"))):
                for p in check_person(who.get("name", ""), who.get("email", ""), login, role):
                    problems.append(f"{sha}: {p}")

    if base == default:
        files = [f["filename"] for f in gh_pages(f"/repos/{repo}/pulls/{number}/files", limit=30)]
        problems += check_changelog(files, os.environ.get("POLICY_CHANGELOG", ""),
                                    os.environ.get("POLICY_CHANGELOG_EXEMPT") or DEFAULT_EXEMPT, labels)
    return problems

# --- command line ----------------------------------------------------------

def git(*args: str) -> str:
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout

def check_range(rev_range: str) -> list[str]:
    problems = []
    out = git("log", "--no-merges", "--format=%H%x00%an%x00%ae%x00%cn%x00%ce%x00%B%x1e", rev_range)
    for record in filter(None, (r.strip("\n") for r in out.split("\x1e"))):
        sha, an, ae, cn, ce, message = record.split("\x00", 5)
        for p in check_message(message.strip("\n"), "commit"):
            problems.append(f"{sha[:7]}: {p}")
        for role, name, email in (("author", an, ae), ("committer", cn, ce)):
            for p in check_person(name, email, None, role):
                problems.append(f"{sha[:7]}: {p}")
    return problems

def report(problems: list[str], ok: str) -> int:
    in_actions = os.environ.get("GITHUB_ACTIONS") == "true"
    for w in WARNINGS:
        print(f"::warning::{w}" if in_actions else f"- (warning) {w}")
    if not problems:
        print(ok)
        return 0
    for p in problems:
        print(f"::error::{p}" if in_actions else f"- {p}")
    print(f"\n{len(problems)} problem(s). The rules: CONTRIBUTING.md, \"Branches, commits and pull requests\".")
    return 1

def main(argv: list[str]) -> int:
    if len(argv) < 2 or argv[1] in ("-h", "--help"):
        print(__doc__)
        return 0 if len(argv) >= 2 else 2
    cmd = argv[1]
    if cmd == "pr":
        try:
            return report(check_pr(), "The pull request follows the rules.")
        except urllib.error.HTTPError as e:
            print(f"::error::GitHub answered {e.code} to {e.url}")
            return 1
    if cmd == "commit-msg" and len(argv) == 3:
        with open(argv[2], encoding="utf-8") as f:
            message = "\n".join(line for line in f.read().split("\n") if not line.startswith("#")).strip("\n")
        message = message.split("\n------------------------ >8 ------------------------")[0]
        return report(check_message(message), "The commit message follows the rules.")
    if cmd == "range" and len(argv) == 3:
        return report(check_range(argv[2]), f"Every commit of {argv[2]} follows the rules.")
    if cmd == "subject" and len(argv) == 3:
        return report(check_subject(argv[2], "title") + check_attribution(argv[2], "title"), "The title follows the rules.")
    print(__doc__)
    return 2

if __name__ == "__main__":
    sys.exit(main(sys.argv))
