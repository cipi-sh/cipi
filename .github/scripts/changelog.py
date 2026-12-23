#!/usr/bin/env python3
# cipi-template: the same file is in every Cipi repository, kept in sync by the maintainers.
"""CHANGELOG.md, read and written the same way by people, CI and the release workflow.

    python3 .github/scripts/changelog.py check             # the format, the order, the version in the code
    python3 .github/scripts/changelog.py latest            # the latest released version: 1.27.0
    python3 .github/scripts/changelog.py notes 1.27.0      # its entry, for the GitHub release
    python3 .github/scripts/changelog.py next              # the version a release would get now
    python3 .github/scripts/changelog.py release [major|minor|patch|X.Y.Z]
                                                           # Unreleased becomes "## [X.Y.Z] — today"
    python3 .github/scripts/changelog.py new-since <rev>   # the latest version, if <rev> did not have it

The file:

    # Changelog

    ## [Unreleased]                     (where the repository keeps one)

    ### Added / Changed / Deprecated / Removed / Fixed / Security / Breaking

    ## [1.27.0] — 2026-12-21

A release takes the level from what Unreleased holds: Breaking or Removed make a
major, Added, Changed or Deprecated a minor, anything else a patch.

Settings, all optional, in .github/release.json:

    {"changelog": "CHANGELOG.md", "unreleased": true, "tag_prefix": "v",
     "stamps": [{"file": "src/Options.php", "pattern": "const VERSION = '([^']+)';"}]}

"stamps" are the places in the code that say the version: check makes sure
they say the latest released one, release writes the new one there.
Standard library only.
"""
from __future__ import annotations

import datetime as dt
import json
import re
import subprocess
import sys
from pathlib import Path

HEADING = re.compile(r"^## \[(?P<version>[^\]]+)\](?:\s+[—–-]\s+(?P<date>\S+))?\s*$")
VERSION = re.compile(r"^\d+\.\d+(?:\.\d+)?$")
MAJOR = ("breaking", "removed")
MINOR = ("added", "changed", "deprecated")

def settings() -> dict:
    p = Path(".github/release.json")
    conf = json.loads(p.read_text(encoding="utf-8")) if p.is_file() else {}
    conf.setdefault("changelog", "CHANGELOG.md")
    conf.setdefault("unreleased", False)
    conf.setdefault("tag_prefix", "")
    conf.setdefault("stamps", [])
    return conf

def vtuple(v: str) -> tuple[int, int, int]:
    parts = [int(x) for x in v.split(".")]
    return tuple((parts + [0, 0, 0])[:3])

def parse(text: str) -> list[dict]:
    """The sections, top to bottom: {version, date, line, body}."""
    sections, current = [], None
    lines = text.split("\n")
    for i, line in enumerate(lines):
        if line.startswith("## "):
            m = HEADING.match(line)
            current = {"heading": line, "line": i + 1, "version": m.group("version") if m else None,
                       "date": m and m.group("date"), "body": []}
            sections.append(current)
        elif current is not None:
            current["body"].append(line)
    for s in sections:
        s["body"] = "\n".join(s["body"]).strip("\n")
    return sections

def released(sections: list[dict]) -> list[dict]:
    return [s for s in sections if s["version"] and s["version"].lower() != "unreleased"]

def check(text: str, conf: dict) -> list[str]:
    problems = []
    if not text.startswith("# Changelog"):
        problems.append("the first line is not \"# Changelog\"")
    sections = parse(text)
    seen, previous = set(), None
    for n, s in enumerate(sections):
        where = f"line {s['line']}"
        v = s["version"]
        if v is None:
            problems.append(f"{where}: {s['heading']!r} is not \"## [X.Y.Z] — YYYY-MM-DD\"")
            continue
        if v.lower() == "unreleased":
            if n != 0:
                problems.append(f"{where}: Unreleased is the first section, or there is none")
            continue
        if not VERSION.match(v):
            problems.append(f"{where}: {v!r} is not a version (X.Y.Z)")
            continue
        try:
            dt.date.fromisoformat(s["date"] or "")
        except ValueError:
            problems.append(f"{where}: [{v}] has no date as YYYY-MM-DD after the dash")
        if vtuple(v) in seen:
            problems.append(f"{where}: [{v}] is there twice")
        elif previous and vtuple(v) >= vtuple(previous["version"]):
            problems.append(f"{where}: [{v}] is below [{previous['version']}], which is not newer than it")
        seen.add(vtuple(v))
        if not s["body"].strip():
            problems.append(f"{where}: [{v}] says nothing")
        previous = s
    if conf.get("unreleased") and (not sections or (sections[0]["version"] or "").lower() != "unreleased"):
        problems.append("the first section is not \"## [Unreleased]\": changes are written there until a release")
    latest = released(sections)
    if latest:
        for stamp in conf.get("stamps", []):
            found = stamp_value(stamp)
            if found is None:
                problems.append(f"{stamp['file']}: the version is not where .github/release.json says")
            elif vtuple(found) != vtuple(latest[0]["version"]):
                problems.append(f"{stamp['file']} says {found}, the changelog's latest release is {latest[0]['version']}")
    return problems

def stamp_value(stamp: dict) -> str | None:
    p = Path(stamp["file"])
    if not p.is_file():
        return None
    m = re.search(stamp["pattern"], p.read_text(encoding="utf-8"), re.MULTILINE)
    return m.group(1) if m else None

def write_stamp(stamp: dict, version: str) -> None:
    p = Path(stamp["file"])
    text = p.read_text(encoding="utf-8")
    m = re.search(stamp["pattern"], text, re.MULTILINE)
    if not m:
        raise SystemExit(f"{stamp['file']}: the version is not where .github/release.json says")
    p.write_text(text[:m.start(1)] + version + text[m.end(1):], encoding="utf-8")

def level_of(unreleased_body: str) -> str:
    heads = [h.strip().lower() for h in re.findall(r"^### (.+)$", unreleased_body, re.MULTILINE)]
    if any(h in MAJOR for h in heads):
        return "major"
    if any(h in MINOR for h in heads):
        return "minor"
    return "patch"

def bump(version: str, level: str) -> str:
    major, minor, patch = vtuple(version)
    if level == "major":
        return f"{major + 1}.0.0"
    if level == "minor":
        return f"{major}.{minor + 1}.0"
    return f"{major}.{minor}.{patch + 1}"

def unreleased_entries(sections: list[dict]) -> str:
    if sections and (sections[0]["version"] or "").lower() == "unreleased":
        body = sections[0]["body"]
        if re.search(r"^\s*[-*] \S|^[^#\s].*\S", body, re.MULTILINE):
            return body
    return ""

def next_version(sections: list[dict], wanted: str | None) -> str:
    body = unreleased_entries(sections)
    if not body:
        raise SystemExit("Unreleased is empty: there is nothing to release")
    latest = released(sections)
    base = latest[0]["version"] if latest else "0.0.0"
    if wanted and VERSION.match(wanted):
        if latest and vtuple(wanted) <= vtuple(base):
            raise SystemExit(f"{wanted} is not newer than {base}")
        return wanted
    return bump(base, wanted or level_of(body))

def release(text: str, conf: dict, wanted: str | None, today: str) -> tuple[str, str]:
    sections = parse(text)
    version = next_version(sections, wanted)
    lines = text.split("\n")
    at = sections[0]["line"]  # the Unreleased heading, 1-based
    lines[at - 1:at] = ["## [Unreleased]", "", f"## [{version}] — {today}"]
    for stamp in conf.get("stamps", []):
        write_stamp(stamp, version)
    return "\n".join(lines), version

def main(argv: list[str]) -> int:
    conf = settings()
    path = Path(conf["changelog"])
    if len(argv) < 2 or argv[1] in ("-h", "--help"):
        print(__doc__)
        return 0 if len(argv) >= 2 else 2
    if not path.is_file():
        print(f"{path}: no such file", file=sys.stderr)
        return 2
    text = path.read_text(encoding="utf-8")
    cmd, args = argv[1], argv[2:]
    if cmd == "check":
        problems = check(text, conf)
        for p in problems:
            print(f"{path}: {p}")
        if not problems:
            print(f"{path}: fine")
        return 1 if problems else 0
    sections = parse(text)
    if cmd == "latest":
        r = released(sections)
        if not r:
            return 1
        print(r[0]["version"])
        return 0
    if cmd == "notes" and len(args) == 1:
        for s in released(sections):
            if vtuple(s["version"]) == vtuple(args[0]):
                print(s["body"])
                return 0
        print(f"{args[0]} is not in {path}", file=sys.stderr)
        return 1
    if cmd == "next":
        print(next_version(sections, args[0] if args else None))
        return 0
    if cmd == "release":
        new_text, version = release(text, conf, args[0] if args else None, dt.date.today().isoformat())
        path.write_text(new_text, encoding="utf-8")
        problems = check(new_text, conf)
        if problems:
            print("\n".join(problems), file=sys.stderr)
            return 1
        print(version)
        return 0
    if cmd == "new-since" and len(args) == 1:
        r = released(sections)
        if not r:
            return 0
        try:
            old = subprocess.run(["git", "show", f"{args[0]}:{path.as_posix()}"], check=True,
                                 capture_output=True, text=True).stdout
            before = {vtuple(s["version"]) for s in released(parse(old)) if VERSION.match(s["version"])}
        except subprocess.CalledProcessError:
            before = set()
        if vtuple(r[0]["version"]) not in before:
            print(r[0]["version"])
        return 0
    print(__doc__)
    return 2

if __name__ == "__main__":
    sys.exit(main(sys.argv))
