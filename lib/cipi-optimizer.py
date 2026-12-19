#!/usr/bin/env python3
"""Cipi Optimizer — check an app's rules and compile them for the engine.

    cipi-optimizer.py compile <app>

stdin:  {"source": <the app's optimizer.json>, "key": "…", "tm": {"en": {…}}, "critical": "css", "engine": true}
stdout: {"compiled": <what nginx preloads for lib/optimizer/engine.js>,
         "http": "<nginx text, http level>", "server": "<nginx text, top of the server>",
         "rewrite": "<nginx text, end of the server>", "source": <the rules, written one way>,
         "needs_engine": bool, "summary": {…}}
A source that is refused: the reason on stderr, status 1.

The source is written by whoever owns the app. Nothing of it reaches nginx's
configuration or the engine as code: paths are globs (a * and nothing else),
texts are literal, selectors are parsed here into a small structure, header
names come from a pattern, and what goes into nginx's text is checked
character by character.
"""
import json
import re
import sys

APP = re.compile(r"^[a-z][a-z0-9]{2,31}$")
RULE_ID = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
LANG = re.compile(r"^[a-z]{2}(-[a-z]{2})?$")
HEADER = re.compile(r"^[A-Za-z][A-Za-z0-9-]{0,63}$")
IDENT = re.compile(r"^-?[A-Za-z_][A-Za-z0-9_-]{0,127}$")
PROP = re.compile(r"^[A-Za-z][A-Za-z0-9:._-]{0,63}$")
SAFE_PATH = re.compile(r"^/[A-Za-z0-9._~%/*+@:,=&!-]{0,299}$")
SAFE_TARGET = re.compile(r"^(https?://[A-Za-z0-9.-]{1,253}(:[0-9]{1,5})?)?/[A-Za-z0-9._~%/+@:,=&?!#-]{0,499}$")
FORBIDDEN_HEADERS = {"content-length", "transfer-encoding", "content-encoding", "connection", "host", "date", "server", "set-cookie",
                     "content-type", "location", "upgrade", "keep-alive", "te", "trailer", "www-authenticate", "proxy-authenticate"}
MAX_RULES, MAX_DEPTH, MAX_REDIRECTS, MAX_TM, MAX_TEXT, MAX_HTML = 300, 6, 2000, 20000, 1000, 20000
OP_KEYS = {"set", "canonical", "headers", "select", "attr", "remove", "text", "html", "before", "after", "prepend", "append",
           "add_class", "remove_class", "replace", "head"}
RULE_KEYS = OP_KEYS | {"id", "match", "not", "enabled", "rules", "note"}


class Refused(Exception):
    pass


def text(v, what, limit=MAX_TEXT, allow_empty=True):
    if not isinstance(v, str):
        raise Refused("%s is a text" % what)
    if len(v) > limit:
        raise Refused("%s is too long (%d characters at most)" % (what, limit))
    if re.search(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]", v):
        raise Refused("%s has a control character in it" % what)
    if not allow_empty and not v.strip():
        raise Refused("%s is empty" % what)
    return v


def globs(v, what):
    items = v if isinstance(v, list) else [v]
    out = []
    for g in items:
        if isinstance(g, dict):
            g = g.get("path")
        if not isinstance(g, str) or not SAFE_PATH.match(g):
            raise Refused("%s: '%s' is not a path — /blog/*, /prodotti/*/recensioni, / (a * for anything, nothing a pattern language reads)" % (what, g))
        g = re.sub(r"\*+", "*", g)
        if g not in out:
            out.append(g)
    if not out or len(out) > 50:
        raise Refused("%s: one to 50 paths" % what)
    return out


# ── selectors ────────────────────────────────────────────────────
TAG = re.compile(r"^(?:[A-Za-z][A-Za-z0-9-]*|\*)")
PART = re.compile(r"""
    \#(?P<id>-?[A-Za-z_][A-Za-z0-9_-]*) |
    \.(?P<cls>-?[A-Za-z_][A-Za-z0-9_-]*) |
    \[\s*(?P<an>[A-Za-z_:][A-Za-z0-9_:.-]*)\s*(?:(?P<op>[~^$*]?=)\s*(?:"(?P<v1>[^"]*)"|'(?P<v2>[^']*)'|(?P<v3>[A-Za-z0-9_-]+))\s*)?\] |
    :not\((?P<not>[^()]+)\)
""", re.X)
HOW = "a tag, #id, .class, [attr], [attr=\"value\"] (also ^= $= *= ~=), :not(…), joined by a space or >"


def compound(s, what, inner=False):
    out, pos = {}, 0
    if not s:
        raise Refused("%s: an empty part" % what)
    m = TAG.match(s)
    if m:
        if m.group(0) != "*":
            out["t"] = m.group(0).lower()
        pos = m.end()
    while pos < len(s):
        m = PART.match(s, pos)
        if not m:
            raise Refused("%s: '%s' is not understood — %s" % (what, s[pos:], HOW))
        if m.group("id"):
            out["id"] = m.group("id")
        elif m.group("cls"):
            out.setdefault("c", []).append(m.group("cls"))
        elif m.group("an"):
            val = m.group("v1") if m.group("v1") is not None else (m.group("v2") if m.group("v2") is not None else (m.group("v3") or ""))
            op = (m.group("op") or "")
            out.setdefault("a", []).append([m.group("an").lower(), op[0] if op else "", text(val, what, 300)])
        elif m.group("not"):
            if inner:
                raise Refused("%s: :not() inside :not()" % what)
            out.setdefault("n", []).append(compound(m.group("not").strip(), what, True))
        pos = m.end()
    if not out and s != "*":
        raise Refused("%s: '%s' is not understood — %s" % (what, s, HOW))
    return out


def selector(v, what):
    v = text(v, what, 500, False).strip()
    alternatives = []
    for alt in split_top(v, ","):
        alt = re.sub(r"\s*>\s*", ">", alt.strip())
        if not alt:
            raise Refused("%s: an empty selector" % what)
        parts, combs, cur, depth = [], [], "", 0
        for ch in alt:
            if ch in "([":
                depth += 1
            elif ch in ")]":
                depth -= 1
            if depth == 0 and ch in " >":
                if cur:
                    parts.append(cur)
                    combs.append(ch)
                    cur = ""
                elif combs and ch == ">":
                    combs[-1] = ">"
                continue
            cur += ch
        if cur:
            parts.append(cur)
        else:
            raise Refused("%s: '%s' ends with nothing to select" % (what, alt))
        if len(parts) > 8:
            raise Refused("%s: eight steps at most" % what)
        comp = [compound(p, what) for p in parts]
        chain = []
        for i in range(len(comp) - 1, -1, -1):
            chain.append([combs[i - 1] if i > 0 else " ", comp[i]])
        alternatives.append(chain)
    if len(alternatives) > 10:
        raise Refused("%s: ten selectors at most" % what)
    return alternatives


def split_top(s, sep):
    out, cur, depth, quote = [], "", 0, ""
    for ch in s:
        if quote:
            cur += ch
            if ch == quote:
                quote = ""
            continue
        if ch in "\"'":
            quote = ch
        elif ch in "([":
            depth += 1
        elif ch in ")]":
            depth -= 1
        if ch == sep and depth == 0:
            out.append(cur)
            cur = ""
        else:
            cur += ch
    out.append(cur)
    return out


# ── rules ────────────────────────────────────────────────────────
def canonical(v, what):
    if v in ("senza-query", "no-query", "noquery", "without-query", "path"):
        return {"k": "canonical", "mode": "noquery"}, "no-query"
    if v in ("self", "se-stessa"):
        return {"k": "canonical", "mode": "self"}, "self"
    if v in ("none", "remove", False, None):
        return {"k": "canonical", "mode": "none"}, "none"
    v = text(v, what, 500, False)
    if not re.match(r"^https?://[^\s\"'<>]+$", v):
        raise Refused("%s is no-query, self, none, or an address: https://example.com{path}" % what)
    return {"k": "canonical", "mode": "url", "v": v}, v


def headers(v, what):
    if not isinstance(v, dict):
        raise Refused("%s is an object: {\"Cache-Control\": \"…\"} (null takes a header away)" % what)
    out = []
    for name, val in v.items():
        if not HEADER.match(str(name)) or name.lower() in FORBIDDEN_HEADERS:
            raise Refused("%s: '%s' is not a header a rule may set" % (what, name))
        if val is not None:
            val = text(val, "%s %s" % (what, name), 2000)
            if "\r" in val or "\n" in val:
                raise Refused("%s %s has a line break in it" % (what, name))
        out.append([name, val])
    return out


def rule_ops(r, where):
    ops, hdr, needs = [], [], False
    src = {}
    if "set" in r:
        s = r["set"]
        if not isinstance(s, dict):
            raise Refused("%s: set is an object — {\"title\": \"…\", \"meta.description\": \"…\"}" % where)
        clean = {}
        for k, v in s.items():
            w = "%s: set %s" % (where, k)
            if k == "title":
                ops.append({"k": "title", "v": text(v, w, MAX_TEXT, False)})
            elif k == "html.lang":
                if not re.match(r"^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})?$", str(v)):
                    raise Refused("%s is a language: it, en, pt-BR" % w)
                ops.append({"k": "lang", "v": v})
            elif k.startswith("meta.") and PROP.match(k[5:]):
                ops.append({"k": "meta", "n": k[5:], "v": None if v is None else text(v, w, 2000)})
            elif k.startswith("header.") and HEADER.match(k[7:]):
                hdr += headers({k[7:]: v}, w)
            elif re.match(r"^(og|twitter|article|product|fb):[A-Za-z0-9:._-]{1,60}$", k):
                kind = "meta" if k.startswith("twitter:") else "prop"
                ops.append({"k": kind, "n": k, "v": None if v is None else text(v, w, 2000)})
            else:
                raise Refused("%s: not something a page's head has — title, meta.<name>, og:<property>, twitter:<name>, html.lang, header.<Name>" % w)
            clean[k] = v
        src["set"] = clean
        needs = needs or any(o["k"] != "hdr" for o in ops)
    if "canonical" in r:
        op, norm = canonical(r["canonical"], "%s: canonical" % where)
        ops.append(op)
        src["canonical"] = norm
        needs = True
    if "headers" in r:
        hdr += headers(r["headers"], "%s: headers" % where)
        src["headers"] = r["headers"]
        needs = True
    if "head" in r:
        ops.append({"k": "head", "v": text(r["head"], "%s: head" % where, MAX_HTML, False)})
        src["head"] = r["head"]
        needs = True
    if "replace" in r:
        reps = r["replace"] if isinstance(r["replace"], list) else [r["replace"]]
        clean = []
        for i, rp in enumerate(reps):
            if not isinstance(rp, dict) or "text" not in rp:
                raise Refused("%s: replace is {\"text\": \"…\", \"with\": \"…\"} (or a list of them)" % where)
            a = text(rp["text"], "%s: replace text" % where, MAX_TEXT, False)
            b = text(rp.get("with", ""), "%s: replace with" % where, MAX_HTML)
            ci = rp.get("case") is False or rp.get("ignore_case") is True
            ops.append({"k": "replace", "a": a, "b": b, "ci": bool(ci)})
            clean.append({"text": a, "with": b, **({"case": False} if ci else {})})
        if len(clean) > 50:
            raise Refused("%s: 50 replacements at most in one rule" % where)
        src["replace"] = clean if isinstance(r["replace"], list) else clean[0]
        needs = True
    element = [k for k in ("attr", "remove", "text", "html", "before", "after", "prepend", "append", "add_class", "remove_class") if k in r]
    if "select" in r:
        if not element:
            raise Refused("%s: select names elements — say what to do with them: attr, text, html, remove, before, after, prepend, append, add_class, remove_class" % where)
        op = {"k": "sel", "s": selector(r["select"], "%s: select" % where)}
        src["select"] = r["select"].strip()
        if "attr" in r:
            if not isinstance(r["attr"], dict) or not r["attr"]:
                raise Refused("%s: attr is an object — {\"loading\": \"lazy\"} (null takes an attribute away)" % where)
            pairs = []
            for an, av in r["attr"].items():
                if not re.match(r"^[A-Za-z_:][A-Za-z0-9_:.-]{0,63}$", str(an)):
                    raise Refused("%s: '%s' is not an attribute's name" % (where, an))
                if av is True:
                    av = ""
                pairs.append([an.lower(), None if av is None or av is False else text(av, "%s: attr %s" % (where, an), 4000)])
            op["attr"] = pairs
            src["attr"] = r["attr"]
        if r.get("remove"):
            if len(element) > 1:
                raise Refused("%s: remove takes the element away — nothing else can be done to it" % where)
            op["remove"] = True
            src["remove"] = True
        for k in ("text", "html", "before", "after", "prepend", "append"):
            if k in r:
                op[k] = text(r[k], "%s: %s" % (where, k), MAX_TEXT if k == "text" else MAX_HTML)
                src[k] = r[k]
        if "text" in r and "html" in r:
            raise Refused("%s: text or html, one of the two" % where)
        for k, ck in (("add_class", "addc"), ("remove_class", "delc")):
            if k in r:
                names = r[k].split() if isinstance(r[k], str) else r[k]
                if not isinstance(names, list) or not names or not all(isinstance(n, str) and IDENT.match(n) for n in names):
                    raise Refused("%s: %s is one or more class names" % (where, k))
                op[ck] = names
                src[k] = " ".join(names)
        ops.append(op)
        needs = True
    elif element:
        raise Refused("%s: %s needs a select — which elements?" % (where, element[0]))
    return ops, hdr, src, needs


def flatten(rules, parent_m, parent_x, depth, seen, out, src_out, prefix):
    if not isinstance(rules, list):
        raise Refused("rules is a list")
    if depth > MAX_DEPTH:
        raise Refused("rules inside rules: %d levels at most" % MAX_DEPTH)
    needs = False
    for i, r in enumerate(rules):
        where = "rule %s%d" % (prefix, i + 1)
        if not isinstance(r, dict):
            raise Refused("%s is an object" % where)
        unknown = set(r) - RULE_KEYS
        if unknown:
            raise Refused("%s: '%s' is not a part of a rule — %s" % (where, sorted(unknown)[0], ", ".join(sorted(RULE_KEYS))))
        rid = r.get("id")
        if rid is None or rid == "":
            n = len(seen) + 1
            while "r%d" % n in seen:
                n += 1
            rid = "r%d" % n
        if not isinstance(rid, str) or not RULE_ID.match(rid):
            raise Refused("%s: an id is lower-case letters, digits, - and _ (64 at most)" % where)
        if rid in seen:
            raise Refused("two rules are called '%s'" % rid)
        seen.add(rid)
        where = "rule '%s'" % rid
        m = list(parent_m)
        x = list(parent_x)
        match = r.get("match", "/*")
        own_not = r.get("not")
        if isinstance(match, dict):
            own_not = match.get("not", own_not)
            match = match.get("path", "/*")
        gm = globs(match, "%s: match" % where)
        if gm != ["/*"] or not m:
            m.append(gm)
        if own_not is not None:
            x.append(globs(own_not, "%s: not" % where))
        enabled = r.get("enabled", True) is not False
        ops, hdr, src, n1 = rule_ops(r, where)
        entry = {"id": rid, "match": gm[0] if len(gm) == 1 else gm}
        if own_not is not None:
            entry["not"] = x[-1][0] if len(x[-1]) == 1 else x[-1]
        if not enabled:
            entry["enabled"] = False
        if isinstance(r.get("note"), str):
            entry["note"] = text(r["note"], "%s: note" % where, 500)
        entry.update(src)
        if (ops or hdr) and enabled:
            c = {"id": rid, "m": m}
            if x:
                c["x"] = x
            if ops:
                c["ops"] = ops
            if hdr:
                c["h"] = hdr
            out.append(c)
            needs = needs or n1
        if "rules" in r:
            kids = []
            n2 = flatten(r["rules"], m, x, depth + 1, seen, out if enabled else [], kids, "%s › " % rid)
            entry["rules"] = kids
            needs = needs or (n2 and enabled)
        elif not ops and not hdr:
            raise Refused("%s does nothing: give it set, canonical, headers, select, replace, head — or rules of its own" % where)
        src_out.append(entry)
        if len(out) > MAX_RULES:
            raise Refused("%d rules at most" % MAX_RULES)
    return needs


def nginx_quote(s):
    """A value for nginx's text. What gets here passed SAFE_PATH or SAFE_TARGET:
    no quote, backslash, $, ;, brace or space is left to escape."""
    if re.search(r'["\\$;{}\s]', s):
        raise Refused("'%s' cannot be written into nginx's configuration" % s)
    return '"' + s + '"'


def keep_query(target):
    """What a visitor asked after the ? follows them — unless the new address has a query of its own."""
    return "" if "?" in target or "#" in target else "$is_args$args"


def compile_source(app, data):
    if not APP.match(app or ""):
        raise Refused("not an app's name")
    source = data.get("source")
    if not isinstance(source, dict):
        raise Refused("the rules are an object: {\"rules\": […]}")
    unknown = set(source) - {"enabled", "rules", "redirects", "translations", "performance", "version", "note"}
    if unknown:
        raise Refused("'%s' is not a part of the rules — rules, redirects, translations, performance, enabled" % sorted(unknown)[0])
    out_rules, src_rules, seen = [], [], set()
    needs = flatten(source.get("rules", []), [], [], 1, seen, out_rules, src_rules, "")
    norm = {"enabled": source.get("enabled", True) is not False, "rules": src_rules}
    compiled = {"v": 1, "app": app, "on": norm["enabled"], "key": str(data.get("key") or ""), "rules": out_rules}
    http, server, rewrite = [], [], []
    v = "cipi_opt_%s" % app

    # Redirects: nginx's own, before the app is asked.
    redirects = source.get("redirects", [])
    if not isinstance(redirects, list) or len(redirects) > MAX_REDIRECTS:
        raise Refused("redirects is a list, %d at most" % MAX_REDIRECTS)
    by_status, src_red, froms = {}, [], set()
    for i, rd in enumerate(redirects):
        w = "redirect %d" % (i + 1)
        if not isinstance(rd, dict):
            raise Refused("%s is {\"from\": \"/old\", \"to\": \"/new\"}" % w)
        frm, to, st = rd.get("from"), rd.get("to"), rd.get("status", 301)
        if not isinstance(frm, str) or not SAFE_PATH.match(frm) or frm.count("*") > 1 or ("*" in frm and not frm.endswith("/*")):
            raise Refused("%s: from is a path, or a folder with /* at its end — /old, /old-blog/*" % w)
        if not isinstance(to, str) or not SAFE_TARGET.match(to.replace("*", "")) or to.count("*") > 1 or ("*" in to and not to.endswith("*")):
            raise Refused("%s: to is a path or an address — /new, https://example.com/new, /blog/* (the rest of a /* from)" % w)
        if "*" in to and "*" not in frm:
            raise Refused("%s: a * in to stands for what the * of from matched" % w)
        if st not in (301, 302, 307, 308):
            raise Refused("%s: status is 301, 302, 307 or 308" % w)
        if frm in froms:
            raise Refused("%s: %s is redirected twice" % (w, frm))
        if frm == to:
            raise Refused("%s: %s to itself" % (w, frm))
        froms.add(frm)
        by_status.setdefault(st, []).append((frm, to))
        src_red.append({"from": frm, "to": to, **({"status": st} if st != 301 else {})})
    if src_red:
        norm["redirects"] = src_red
    for st in sorted(by_status):
        http.append("map $uri $%s_r%d {" % (v, st))
        http.append('    default "";')
        for frm, to in by_status[st]:
            if frm.endswith("/*"):
                base = re.escape(frm[:-1])
                http.append('    "~^%s(?<cipi_opt_rest>.*)$" %s;' % (base, nginx_quote(to[:-1] if to.endswith("*") else to)[:-1] + ("$cipi_opt_rest" if to.endswith("*") else "") + keep_query(to) + '"'))
            else:
                http.append("    %s %s;" % (nginx_quote(frm), nginx_quote(to)[:-1] + keep_query(to) + '"'))
        http.append("}")
        rewrite.append("if ($%s_r%d) { return %d $%s_r%d; }" % (v, st, st, v, st))

    # Translations: a language is a folder in front of the address.
    tr = source.get("translations")
    if tr:
        if not isinstance(tr, dict):
            raise Refused("translations is an object: {\"source\": \"it\", \"languages\": [\"en\"]}")
        src_lang = tr.get("source", "en")
        langs = tr.get("languages", [])
        if not LANG.match(str(src_lang)):
            raise Refused("translations: source is the language the site is written in — it, en, pt-br")
        if not isinstance(langs, list) or not langs or len(langs) > 40 or not all(isinstance(l, str) and LANG.match(l) for l in langs) or len(set(langs)) != len(langs):
            raise Refused("translations: languages is a list of languages — [\"en\", \"de\"] (lower case, 40 at most)")
        if src_lang in langs:
            raise Refused("translations: %s is the language the site is written in" % src_lang)
        skip = globs(tr["skip"], "translations: skip") if tr.get("skip") else []
        tms = data.get("tm") or {}
        tm, counts = {}, {}
        for l in langs:
            entries = tms.get(l) or {}
            if not isinstance(entries, dict):
                raise Refused("translations: the memory of %s is an object — {\"text\": \"translation\"}" % l)
            if len(entries) > MAX_TM:
                raise Refused("translations: %d texts at most for a language (%s has %d)" % (MAX_TM, l, len(entries)))
            clean = {}
            for k, val in entries.items():
                if not isinstance(val, str) or not isinstance(k, str):
                    continue
                key = re.sub(r"\s+", " ", k).strip()
                if key and val.strip() and len(key) <= 2000 and len(val) <= MAX_HTML:
                    clean[key] = val.strip()
            tm[l] = clean
            counts[l] = len(clean)
        compiled["i18n"] = {"source": src_lang, "langs": langs, "tm": tm, "alternates": tr.get("alternates", True) is not False,
                            "collect": tr.get("collect") is True, **({"skip": skip} if skip else {})}
        norm["translations"] = {"source": src_lang, "languages": langs, **({"skip": tr["skip"]} if skip else {}),
                                **({"alternates": False} if tr.get("alternates") is False else {}), **({"collect": True} if tr.get("collect") is True else {})}
        alt = "|".join(re.escape(l) for l in langs)
        # The language and the address the app knows are read from the request
        # as it was asked ($request_uri never changes): nginx goes through a
        # server's own directives again at every internal redirect, and what
        # was set from $uri on the first pass would be lost on the second.
        http += ["map $request_uri $%s_lang {" % v, '    default "";', '    "~^/(?<cipi_opt_l>%s)(?:[/?]|$)" $cipi_opt_l;' % alt, "}",
                 "map $request_uri $%s_path {" % v, '    default "";', '    "~^/(?:%s)(?<cipi_opt_p>/[^?]*)" $cipi_opt_p;' % alt, '    "~^/(?:%s)(?:\\?|$)" "/";' % alt, "}"]
        rewrite.append('if ($uri ~ "^/(?:%s)(?:/|$)") { rewrite "^/(?:%s)/?(.*)$" /$1 last; }' % (alt, alt))
        needs = True
    else:
        counts = {}

    # Performance.
    pf = source.get("performance")
    formats = []
    if pf:
        if not isinstance(pf, dict):
            raise Refused("performance is an object")
        unknown = set(pf) - {"lazy_images", "eager_images", "defer_scripts", "defer_keep", "preconnect", "critical_css", "images"}
        if unknown:
            raise Refused("performance: '%s' is not one of — lazy_images, eager_images, defer_scripts, defer_keep, preconnect, critical_css, images" % sorted(unknown)[0])
        perf, npf = {}, {}
        if pf.get("lazy_images"):
            eager = pf.get("eager_images", 1)
            if not isinstance(eager, int) or isinstance(eager, bool) or eager < 0 or eager > 20:
                raise Refused("performance: eager_images is 0 to 20 — the first images of a page, loaded at once")
            perf.update(lazy=True, eager=eager)
            npf.update(lazy_images=True, **({"eager_images": eager} if eager != 1 else {}))
        if pf.get("defer_scripts"):
            keep = pf.get("defer_keep", [])
            if not isinstance(keep, list) or len(keep) > 50 or not all(isinstance(k, str) and 0 < len(k) <= 200 for k in keep):
                raise Refused("performance: defer_keep is a list of texts — a script whose address has one of them is left as it is")
            perf.update(defer=True, **({"keep": keep} if keep else {}))
            npf.update(defer_scripts=True, **({"defer_keep": keep} if keep else {}))
        if pf.get("preconnect"):
            perf["preconnect"] = True
            npf["preconnect"] = True
        if pf.get("critical_css"):
            css = data.get("critical")
            if not isinstance(pf["critical_css"], str) or not re.match(r"^[A-Za-z0-9._/-]{1,200}$", pf["critical_css"]) or ".." in pf["critical_css"]:
                raise Refused("performance: critical_css is a file of the app, from its current release — resources/css/critical.css")
            if not isinstance(css, str) or not css.strip():
                raise Refused("performance: critical_css — %s was not found, or is empty" % pf["critical_css"])
            if len(css) > 150000:
                raise Refused("performance: the critical CSS is over 150 KB — it is meant to be what the first screen needs")
            perf.update(critical=re.sub(r"</(style)", r"<\\/\1", css, flags=re.I).strip(), css=True)
            npf["critical_css"] = pf["critical_css"]
        if pf.get("images"):
            formats = pf["images"] if isinstance(pf["images"], list) else [pf["images"]]
            if not formats or not all(f in ("webp", "avif") for f in formats) or len(set(formats)) != len(formats):
                raise Refused("performance: images is webp, avif, or both — [\"webp\", \"avif\"]")
            npf["images"] = formats
            tries = "".join(" $cipi_opt_img$cipi_opt_%s" % f for f in ("avif", "webp") if f in formats)
            server += ['location ~* "^(?<cipi_opt_img>.+\\.(?:png|jpe?g))$" {',
                       "    types { image/avif avif; image/webp webp; image/png png; image/jpeg jpg jpeg; }",
                       '    add_header Vary "Accept" always;', "    expires 30d;", "    access_log off;",
                       "    try_files%s $uri =404;" % tries, "}"]
        if perf:
            compiled["perf"] = perf
            needs = True
        if npf:
            norm["performance"] = npf
    if isinstance(source.get("note"), str):
        norm["note"] = text(source["note"], "note", 500)

    engine = needs or any("h" in r or "ops" in r for r in out_rules)
    if engine and not data.get("engine", True):
        raise Refused("these rules change pages: they need the engine (nginx's JavaScript module) — cipi optimizer engine install. Redirects and images alone do not.")
    size = len(json.dumps(compiled, separators=(",", ":")))
    if size > 8 * 1048576:
        raise Refused("the rules and the translations are %d MB once compiled: 8 MB at most" % (size // 1048576))
    http = ["js_preload_object %s from %s;" % (v, "__COMPILED__"), "js_preload_object %s_draft from %s;" % (v, "__DRAFT__")] + http if engine else http
    summary = {"rules": len(out_rules), "redirects": len(src_red), "languages": norm.get("translations", {}).get("languages", []),
               "translations": counts, "performance": sorted((norm.get("performance") or {}).keys()), "images": formats,
               "engine": engine, "i18n": bool(tr), "bytes": size}
    return {"compiled": compiled, "http": "\n".join(http), "server": "\n".join(server), "rewrite": "\n".join(rewrite),
            "source": norm, "needs_engine": engine, "summary": summary}


def main():
    if len(sys.argv) != 3 or sys.argv[1] != "compile":
        sys.stderr.write("usage: cipi-optimizer.py compile <app>\n")
        return 2
    try:
        data = json.load(sys.stdin)
    except ValueError as e:
        sys.stderr.write("not JSON: %s\n" % e)
        return 1
    try:
        json.dump(compile_source(sys.argv[2], data), sys.stdout, separators=(",", ":"), ensure_ascii=False)
        sys.stdout.write("\n")
        return 0
    except Refused as r:
        sys.stderr.write("%s\n" % r)
        return 1


if __name__ == "__main__":
    sys.exit(main())
