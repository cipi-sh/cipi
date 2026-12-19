/*
 * Cipi Optimizer — the engine (nginx JavaScript module, njs >= 0.8.0).
 *
 * nginx hands every answer of an app to header() and body(). An answer that
 * is not a 200 text/html page in UTF-8 goes through untouched, byte for
 * byte. A page is read whole (up to MAX_BYTES), split into its tags and
 * texts, and the rules that match its address are applied; only the tags and
 * texts a rule changes are written again — everything else is given back as
 * the app sent it.
 *
 * The rules are not read here from anything a visitor or an app can write:
 * they come from an object nginx loads when it reads its configuration
 * (js_preload_object cipi_opt_<app>), compiled and checked by
 * cipi-optimizer.py. No pattern in them is a regular expression: paths are
 * globs, texts are literal, selectors are already parsed.
 *
 * Variables set by Cipi in the app's server: $cipi_opt_app (the app),
 * $cipi_opt_lang (the language of a translated address, or empty).
 */

var MAX_BYTES = 3145728;
var VOID = { area: 1, base: 1, br: 1, col: 1, embed: 1, hr: 1, img: 1, input: 1, link: 1, meta: 1, param: 1, source: 1, track: 1, wbr: 1 };
var RAW = { script: 1, style: 1, textarea: 1, title: 1 };
// An open tag of the left closes an open element of the right, when it is the innermost one.
var CLOSES = {
    li: { li: 1 }, dt: { dt: 1, dd: 1 }, dd: { dt: 1, dd: 1 }, tr: { tr: 1, td: 1, th: 1 }, td: { td: 1, th: 1 }, th: { td: 1, th: 1 },
    option: { option: 1 }, optgroup: { option: 1, optgroup: 1 }, thead: { tr: 1, td: 1, th: 1 }, tbody: { tr: 1, td: 1, th: 1, thead: 1, tbody: 1 }, tfoot: { tr: 1, td: 1, th: 1, tbody: 1 }
};
var P_CLOSERS = { address: 1, article: 1, aside: 1, blockquote: 1, div: 1, dl: 1, fieldset: 1, footer: 1, form: 1, h1: 1, h2: 1, h3: 1, h4: 1, h5: 1, h6: 1, header: 1, hr: 1, main: 1, nav: 1, ol: 1, p: 1, pre: 1, section: 1, table: 1, ul: 1 };
var TEXT_ATTRS = { alt: 1, title: 1, placeholder: 1, 'aria-label': 1 };

var active = false, chunks = [], size = 0, passthrough = false, ctx = null;

function rulesFor(r) {
    var app = r.variables.cipi_opt_app;
    if (!app) { return null; }
    var mode = String(r.headersIn['X-Cipi-Optimizer'] || '');
    var set = globalThis['cipi_opt_' + app];
    if (!set) { return null; }
    if (mode) {
        // Only who holds the app's key (Cipi itself, for a preview) may ask for the page as it was, or for the draft.
        var i = mode.indexOf(':'), what = i > 0 ? mode.substring(0, i) : '', key = i > 0 ? mode.substring(i + 1) : '';
        if (key && set.key && key === set.key) {
            if (what === 'off') { return null; }
            if (what === 'draft') { return globalThis['cipi_opt_' + app + '_draft'] || null; }
        }
    }
    return set;
}

function glob(pattern, s) {
    // "*" is any run of characters; everything else is itself. No backtracking beyond the classic two pointers.
    var p = 0, i = 0, star = -1, mark = 0, pl = pattern.length, sl = s.length;
    while (i < sl) {
        if (p < pl && pattern.charAt(p) === '*') { star = p++; mark = i; }
        else if (p < pl && pattern.charAt(p) === s.charAt(i)) { p++; i++; }
        else if (star >= 0) { p = star + 1; i = ++mark; }
        else { return false; }
    }
    while (p < pl && pattern.charAt(p) === '*') { p++; }
    return p === pl;
}

function anyGlob(list, s) {
    for (var i = 0; i < list.length; i++) { if (glob(list[i], s)) { return true; } }
    return false;
}

function matches(rule, path) {
    var m = rule.m, i;
    for (i = 0; i < m.length; i++) { if (!anyGlob(m[i], path)) { return false; } }
    if (rule.x) { for (i = 0; i < rule.x.length; i++) { if (anyGlob(rule.x[i], path)) { return false; } } }
    return true;
}

function header(r) {
    active = false; chunks = []; size = 0; passthrough = false; ctx = null;
    var set = rulesFor(r);
    if (!set || !set.on) { return; }
    var lang = r.variables.cipi_opt_lang || '';
    // The address as it was asked — not the file or the script nginx ended up at (/index.php, /index.html).
    var asked = String(r.variables.request_uri || r.uri), q = asked.search(/[?#]/);
    var path = r.variables.cipi_opt_path || (q < 0 ? asked : asked.substring(0, q)) || '/';
    var i, j, h, rule, list = [];
    for (i = 0; i < set.rules.length; i++) {
        rule = set.rules[i];
        if (matches(rule, path)) { list.push(rule); }
    }
    // Response headers a rule sets, on any answer of a matching address.
    for (i = 0; i < list.length; i++) {
        h = list[i].h;
        if (h) { for (j = 0; j < h.length; j++) { if (h[j][1] === null) { delete r.headersOut[h[j][0]]; } else { r.headersOut[h[j][0]] = h[j][1]; } } }
    }
    // A redirect the app sends to one of its own addresses keeps the visitor's language.
    if (lang && set.i18n) {
        var loc = r.headersOut['Location'];
        if (loc && loc.charAt(0) === '/' && loc.charAt(1) !== '/') { r.headersOut['Location'] = localUrl(set.i18n, lang, loc); }
    }
    if (r.status !== 200 || r.method !== 'GET') { return; }
    var ct = String(r.headersOut['Content-Type'] || '').toLowerCase();
    if (ct.indexOf('text/html') !== 0) { return; }
    if (ct.indexOf('charset=') > 0 && ct.indexOf('utf-8') < 0) { return; }
    if (r.headersOut['Content-Encoding']) { return; }
    var cl = r.headersOut['Content-Length'];
    if (cl && Number(cl) > MAX_BYTES) { return; }
    var work = false;
    for (i = 0; i < list.length; i++) { if (list[i].ops && list[i].ops.length) { work = true; break; } }
    if (!work && !set.perf && !(lang && set.i18n) && !(set.i18n && set.i18n.alternates)) { return; }
    ctx = { set: set, rules: list, lang: lang, path: path, host: r.headersIn['Host'] || r.variables.host, scheme: r.variables.cipi_opt_scheme || r.variables.scheme, args: r.variables.args || '', app: r.variables.cipi_opt_app };
    active = true;
    delete r.headersOut['Content-Length'];
    delete r.headersOut['ETag'];
    if (lang && set.i18n) { r.headersOut['Content-Language'] = lang; }
}

function body(r, data, flags) {
    if (!active || passthrough) { r.sendBuffer(data, flags); return; }
    chunks.push(data);
    size += data.length;
    if (size > MAX_BYTES) {
        // Too big to hold: what was kept goes out as it came, and the rest follows untouched.
        passthrough = true;
        r.sendBuffer(Buffer.concat(chunks), flags);
        chunks = [];
        return;
    }
    if (!flags.last) { return; }
    var raw = Buffer.concat(chunks), out;
    chunks = [];
    try {
        var html = raw.toString('utf8');
        out = html.indexOf('\uFFFD') >= 0 ? raw : rewrite(html, ctx, r);
    } catch (e) {
        r.error('cipi optimizer: ' + e + ' — the page is sent as the app made it');
        out = raw;
    }
    r.sendBuffer(out, flags);
}

/* ── the page, in pieces ─────────────────────────────────────────── */

// Tokens: {t:'x', s} text · {t:'o', n, a:[[name, value|null]], s, sc} open tag · {t:'c', n, s} close tag · {t:'r', s} anything else (comment, doctype, raw content).
function tokenize(html) {
    var out = [], i = 0, n = html.length, lt, end, name, c, tag;
    while (i < n) {
        lt = html.indexOf('<', i);
        if (lt < 0) { out.push({ t: 'x', s: html.substring(i) }); break; }
        if (lt > i) { out.push({ t: 'x', s: html.substring(i, lt) }); }
        c = html.charAt(lt + 1);
        if (c === '!') {
            if (html.substr(lt, 4) === '<!--') { end = html.indexOf('-->', lt + 4); end = end < 0 ? n : end + 3; }
            else { end = html.indexOf('>', lt); end = end < 0 ? n : end + 1; }
            out.push({ t: 'r', s: html.substring(lt, end) }); i = end; continue;
        }
        if (c === '?') { end = html.indexOf('>', lt); end = end < 0 ? n : end + 1; out.push({ t: 'r', s: html.substring(lt, end) }); i = end; continue; }
        if (c === '/') {
            end = html.indexOf('>', lt); if (end < 0) { out.push({ t: 'x', s: html.substring(lt) }); break; }
            name = html.substring(lt + 2, end).replace(/[\s\/].*$/, '').toLowerCase();
            out.push({ t: 'c', n: name, s: html.substring(lt, end + 1) }); i = end + 1; continue;
        }
        if (!/[A-Za-z]/.test(c)) { out.push({ t: 'x', s: '<' }); i = lt + 1; continue; }
        tag = openTag(html, lt);
        if (!tag) { out.push({ t: 'x', s: html.substring(lt) }); break; }
        out.push(tag); i = tag.e;
        if (RAW[tag.n] && !tag.sc) {
            // What is inside a script, a style, a textarea or a title is text, whatever it looks like.
            var lower = '</' + tag.n, at = i, found = -1;
            while (at < n) {
                found = indexOfCI(html, lower, at);
                if (found < 0) { break; }
                c = html.charAt(found + lower.length);
                if (c === '>' || c === ' ' || c === '\n' || c === '\t' || c === '/' || c === '\r') { break; }
                at = found + 1; found = -1;
            }
            if (found < 0) { out.push({ t: tag.n === 'title' || tag.n === 'textarea' ? 'x' : 'r', s: html.substring(i), raw: tag.n }); i = n; }
            else { if (found > i) { out.push({ t: tag.n === 'title' || tag.n === 'textarea' ? 'x' : 'r', s: html.substring(i, found), raw: tag.n }); } i = found; }
        }
    }
    return out;
}

function indexOfCI(s, needle, from) {
    var a = s.indexOf(needle, from), b = s.indexOf(needle.toUpperCase(), from);
    if (a < 0) { return b; }
    if (b < 0) { return a; }
    return a < b ? a : b;
}

function openTag(html, lt) {
    var n = html.length, i = lt + 1, start = i, c, name, attrs = [], an, av, q, sc = false;
    while (i < n && !/[\s\/>]/.test(html.charAt(i))) { i++; }
    name = html.substring(start, i).toLowerCase();
    for (;;) {
        while (i < n && /[\s\/]/.test(c = html.charAt(i))) { if (c === '/' && html.charAt(i + 1) === '>') { sc = true; } i++; }
        if (i >= n) { return null; }
        if (html.charAt(i) === '>') { i++; break; }
        start = i;
        while (i < n && !/[\s=>\/]/.test(html.charAt(i))) { i++; }
        an = html.substring(start, i).toLowerCase(); av = null;
        while (i < n && /\s/.test(html.charAt(i))) { i++; }
        if (html.charAt(i) === '=') {
            i++;
            while (i < n && /\s/.test(html.charAt(i))) { i++; }
            q = html.charAt(i);
            if (q === '"' || q === "'") { start = ++i; i = html.indexOf(q, i); if (i < 0) { return null; } av = html.substring(start, i); i++; }
            else { start = i; while (i < n && !/[\s>]/.test(html.charAt(i))) { i++; } av = html.substring(start, i); }
        }
        if (an) { attrs.push([an, av]); }
    }
    return { t: 'o', n: name, a: attrs, s: html.substring(lt, i), sc: sc, e: i };
}

function esc(s) { return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;'); }
function escAttr(s) { return esc(s).replace(/"/g, '&quot;'); }
function unesc(s) { return String(s).replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#0?39;/g, "'").replace(/&amp;/g, '&'); }

function attr(tok, name) {
    for (var i = 0; i < tok.a.length; i++) { if (tok.a[i][0] === name) { return tok.a[i][1] === null ? '' : tok.a[i][1]; } }
    return undefined;
}
function setAttr(tok, name, value) {
    tok.d = true;
    for (var i = 0; i < tok.a.length; i++) {
        if (tok.a[i][0] === name) { if (value === null) { tok.a.splice(i, 1); } else { tok.a[i][1] = value; tok.a[i][2] = true; } return; }
    }
    if (value !== null) { tok.a.push([name, value, true]); }
}
function serialize(tok) {
    if (!tok.d) { return tok.s; }
    var s = '<' + tok.n, i, a;
    for (i = 0; i < tok.a.length; i++) {
        a = tok.a[i];
        // A value the app wrote is given back as it was; one a rule wrote is escaped.
        s += ' ' + a[0] + (a[1] === null ? '' : '="' + (a[2] ? escAttr(a[1]) : String(a[1]).replace(/"/g, '&quot;')) + '"');
    }
    return s + (tok.sc ? ' />' : '>');
}

/* ── selectors (parsed by cipi-optimizer.py) ─────────────────────── */

function simple(c, el) {
    var i, v, a, cls;
    if (c.t && c.t !== el.n) { return false; }
    if (c.id && attr(el, 'id') !== c.id) { return false; }
    if (c.c) {
        cls = ' ' + (attr(el, 'class') || '').replace(/\s+/g, ' ') + ' ';
        for (i = 0; i < c.c.length; i++) { if (cls.indexOf(' ' + c.c[i] + ' ') < 0) { return false; } }
    }
    if (c.a) {
        for (i = 0; i < c.a.length; i++) {
            a = c.a[i]; v = attr(el, a[0]);
            if (v === undefined) { return false; }
            if (a[1] === '=' && v !== a[2]) { return false; }
            if (a[1] === '^' && v.indexOf(a[2]) !== 0) { return false; }
            if (a[1] === '$' && (v.length < a[2].length || v.lastIndexOf(a[2]) !== v.length - a[2].length)) { return false; }
            if (a[1] === '*' && v.indexOf(a[2]) < 0) { return false; }
            if (a[1] === '~' && (' ' + v.replace(/\s+/g, ' ') + ' ').indexOf(' ' + a[2] + ' ') < 0) { return false; }
        }
    }
    if (c.n) { for (i = 0; i < c.n.length; i++) { if (simple(c.n[i], el)) { return false; } } }
    return true;
}

// chain: [[combinator, compound], …] from the element itself (the last compound of the selector) up to its ancestors.
function chainMatches(chain, el, stack) {
    if (!simple(chain[0][1], el)) { return false; }
    var at = stack.length - 1, i, comb, found;
    for (i = 1; i < chain.length; i++) {
        comb = chain[i - 1][0];
        if (comb === '>') {
            if (at < 0 || !simple(chain[i][1], stack[at])) { return false; }
            at--;
        } else {
            found = false;
            while (at >= 0) { if (simple(chain[i][1], stack[at--])) { found = true; break; } }
            if (!found) { return false; }
        }
    }
    return true;
}
function selects(sel, el, stack) {
    for (var i = 0; i < sel.length; i++) { if (chainMatches(sel[i], el, stack)) { return true; } }
    return false;
}

/* ── translations ────────────────────────────────────────────────── */

function localUrl(i18n, lang, url) {
    // "/x" → "/<lang>/x", unless it is a file, already has a language, or is one of the addresses left alone.
    if (!url || url.charAt(0) !== '/' || url.charAt(1) === '/') { return url; }
    var q = url.search(/[?#]/), p = q < 0 ? url : url.substring(0, q), rest = q < 0 ? '' : url.substring(q), i;
    for (i = 0; i < i18n.langs.length; i++) { if (p === '/' + i18n.langs[i] || p.indexOf('/' + i18n.langs[i] + '/') === 0) { return url; } }
    if (/\.[A-Za-z0-9]{2,5}$/.test(p) && !/\.(html?|php)$/i.test(p)) { return url; }
    if (i18n.skip && anyGlob(i18n.skip, p)) { return url; }
    return '/' + lang + (p === '/' ? '/' : p) + rest;
}

function translate(tm, text) {
    var m = /^(\s*)([\s\S]*?)(\s*)$/.exec(text), core = m[2];
    if (core.length < 1 || core.length > 2000) { return null; }
    var key = core.replace(/\s+/g, ' '), hit = tm[key];
    if (hit === undefined) { hit = tm[unesc(key)]; }
    return hit === undefined ? null : m[1] + hit + m[3];
}

function missing(c, text) {
    var core = text.replace(/\s+/g, ' ').replace(/^ | $/g, '');
    if (core.length < 2 || core.length > 300 || !/[A-Za-zÀ-ɏЀ-ӿ]/.test(core)) { return; }
    try {
        var d = ngx.shared && ngx.shared.cipi_opt_missing;
        if (d) { d.set(c.app + '\n' + c.lang + '\n' + core, '1'); }
    } catch (e) { /* the list is full, or there is none: nothing is lost but a hint */ }
}

/* ── the rewrite ─────────────────────────────────────────────────── */

function fill(template, c) {
    return String(template).replace(/\{(title|h1|path|host|lang|url)\}/g, function (all, k) {
        if (k === 'title') { return c.title; }
        if (k === 'h1') { return c.h1; }
        if (k === 'path') { return c.path; }
        if (k === 'host') { return c.host; }
        if (k === 'lang') { return c.lang || (c.set.i18n ? c.set.i18n.source : ''); }
        return c.scheme + '://' + c.host + c.path;
    });
}

function rewrite(html, c, r) {
    var toks = tokenize(html), set = c.set, i18n = set.i18n || null, perf = set.perf || null, tm = (c.lang && i18n && i18n.tm) ? (i18n.tm[c.lang] || {}) : null;
    var i, j, k, tok, rule, op, stack = [], n = toks.length;

    // First pass: what the page says about itself, and where each element ends.
    c.title = ''; c.h1 = '';
    var head = -1, headEnd = -1, htmlTag = -1, titleAt = -1, open = [], inH1 = -1, top;
    for (i = 0; i < n; i++) {
        tok = toks[i];
        if (tok.t === 'o') {
            if (tok.n === 'p') { while (open.length && toks[open[open.length - 1]].n === 'p') { toks[open.pop()].end = i; } }
            if (P_CLOSERS[tok.n] && open.length && toks[open[open.length - 1]].n === 'p') { toks[open.pop()].end = i; }
            if (CLOSES[tok.n]) { while (open.length && CLOSES[tok.n][toks[open[open.length - 1]].n]) { toks[open.pop()].end = i; } }
            if (tok.n === 'html' && htmlTag < 0) { htmlTag = i; }
            if (tok.n === 'head' && head < 0) { head = i; }
            if (tok.n === 'title' && titleAt < 0 && head >= 0 && headEnd < 0) { titleAt = i; }
            if (tok.n === 'h1' && inH1 < 0 && !c.h1) { inH1 = i; }
            if (!VOID[tok.n] && !tok.sc) { open.push(i); } else { tok.end = i; }
        } else if (tok.t === 'c') {
            for (j = open.length - 1; j >= 0; j--) { if (toks[open[j]].n === tok.n) { break; } }
            if (j >= 0) { while (open.length > j) { top = open.pop(); toks[top].end = i; } }
            if (tok.n === 'head' && headEnd < 0) { headEnd = i; }
            if (tok.n === 'h1' && inH1 >= 0) { inH1 = -1; }
        } else if (tok.t === 'x') {
            if (tok.raw === 'title' && titleAt === i - 1) { c.title = unesc(tok.s.replace(/\s+/g, ' ').replace(/^ | $/g, '')); }
            else if (inH1 >= 0) { c.h1 += unesc(tok.s); }
        }
    }
    while (open.length) { toks[open.pop()].end = n; }
    c.h1 = c.h1.replace(/\s+/g, ' ').replace(/^ | $/g, '');

    var headOps = { title: null, meta: {}, prop: {}, canonical: null, lang: null, add: [] }, selOps = [], reps = [];
    for (i = 0; i < c.rules.length; i++) {
        rule = c.rules[i];
        for (j = 0; rule.ops && j < rule.ops.length; j++) {
            op = rule.ops[j];
            if (op.k === 'title') { headOps.title = op.v; }
            else if (op.k === 'meta') { headOps.meta[op.n] = op.v; }
            else if (op.k === 'prop') { headOps.prop[op.n] = op.v; }
            else if (op.k === 'canonical') { headOps.canonical = op; }
            else if (op.k === 'lang') { headOps.lang = op.v; }
            else if (op.k === 'head') { headOps.add.push(op.v); }
            else if (op.k === 'sel') { selOps.push(op); }
            else if (op.k === 'replace') { reps.push(op); }
        }
    }

    // Second pass: every tag against the rules, every text against the replacements and the translations.
    var skipTo = -1, images = 0, origins = [], haveHint = {}, inHead = false, depthNo = 0;
    var before = {}, after = {}, inner = {}, drop = {};
    for (i = 0; i < n; i++) {
        tok = toks[i];
        if (i < skipTo) { continue; }
        if (tok.t === 'o') {
            while (stack.length && stack[stack.length - 1].end !== undefined && stack[stack.length - 1].end <= i) { stack.pop(); }
            if (tok.n === 'head') { inHead = true; }
            for (j = 0; j < selOps.length; j++) {
                op = selOps[j];
                if (!selects(op.s, tok, stack)) { continue; }
                if (op.remove) { drop[i] = true; break; }
                if (op.attr) { for (k = 0; k < op.attr.length; k++) { setAttr(tok, op.attr[k][0], op.attr[k][1] === null ? null : fill(op.attr[k][1], c)); } }
                if (op.addc || op.delc) { setAttr(tok, 'class', classes(attr(tok, 'class') || '', op.addc, op.delc)); }
                if (op.text !== undefined && op.text !== null) { inner[i] = esc(fill(op.text, c)); }
                if (op.html !== undefined && op.html !== null) { inner[i] = fill(op.html, c); }
                if (op.before) { before[i] = (before[i] || '') + fill(op.before, c); }
                if (op.after) { after[i] = (after[i] || '') + fill(op.after, c); }
                if (op.prepend) { tok.pre = (tok.pre || '') + fill(op.prepend, c); }
                if (op.append) { tok.app = (tok.app || '') + fill(op.append, c); }
            }
            if (drop[i]) { skipTo = (tok.end === undefined ? i : tok.end) + 1; tok.gone = true; markGone(toks, i, skipTo); continue; }
            if (perf) {
                if (tok.n === 'img') {
                    images++;
                    if (perf.lazy && attr(tok, 'loading') === undefined) {
                        if (images > perf.eager) { setAttr(tok, 'loading', 'lazy'); if (attr(tok, 'decoding') === undefined) { setAttr(tok, 'decoding', 'async'); } }
                        else if (images === 1 && attr(tok, 'fetchpriority') === undefined) { setAttr(tok, 'fetchpriority', 'high'); }
                    }
                } else if (tok.n === 'iframe' && perf.lazy && attr(tok, 'loading') === undefined) { setAttr(tok, 'loading', 'lazy'); }
                else if (tok.n === 'script' && perf.defer && inHead) {
                    var src = attr(tok, 'src'), ty = attr(tok, 'type');
                    if (src && attr(tok, 'defer') === undefined && attr(tok, 'async') === undefined && attr(tok, 'nomodule') === undefined && (!ty || ty === 'text/javascript') && !(perf.keep && containsAny(src, perf.keep))) { setAttr(tok, 'defer', null); tok.a.push(['defer', null]); tok.d = true; }
                }
                else if (tok.n === 'link' && perf.css && inHead && attr(tok, 'rel') === 'stylesheet' && (attr(tok, 'media') === undefined || attr(tok, 'media') === 'all') && attr(tok, 'href')) {
                    after[i] = (after[i] || '') + '<noscript>' + tok.s + '</noscript>';
                    setAttr(tok, 'media', 'print'); setAttr(tok, 'onload', "this.media='all'");
                }
                if (perf.preconnect && inHead) {
                    var rel = tok.n === 'link' ? (attr(tok, 'rel') || '') : '';
                    var u = tok.n === 'link' ? (/^(stylesheet|preload|modulepreload|preconnect|dns-prefetch)$/.test(rel) ? attr(tok, 'href') : undefined) : (tok.n === 'script' ? attr(tok, 'src') : undefined);
                    if (rel === 'preconnect' || rel === 'dns-prefetch') { haveHint[originOf(u)] = 1; }
                    else if (u) { var o = originOf(u); if (o && o.indexOf('//' + c.host) < 0 && origins.indexOf(o) < 0 && origins.length < 4) { origins.push(o); } }
                }
            }
            if (tm !== null || (c.lang && i18n)) {
                if (tok.n === 'a' || tok.n === 'area') { var hr = attr(tok, 'href'); if (hr !== undefined) { var nh = localUrl(i18n, c.lang, hr); if (nh !== hr) { setAttr(tok, 'href', nh); tok.a[idx(tok, 'href')][2] = false; } } }
                else if (tok.n === 'form') { var ac = attr(tok, 'action'); if (ac !== undefined) { var na = localUrl(i18n, c.lang, ac); if (na !== ac) { setAttr(tok, 'action', na); tok.a[idx(tok, 'action')][2] = false; } } }
                if (tm !== null) {
                    if (attr(tok, 'translate') === 'no' || (' ' + (attr(tok, 'class') || '') + ' ').indexOf(' notranslate ') >= 0) { tok.nt = true; }
                    if (!tok.nt && !noTranslate(stack)) {
                        for (k = 0; k < tok.a.length; k++) {
                            var an = tok.a[k][0], av = tok.a[k][1];
                            if (av && (TEXT_ATTRS[an] || (an === 'content' && tok.n === 'meta' && /^(description|og:title|og:description|twitter:title|twitter:description)$/.test(attr(tok, 'name') || attr(tok, 'property') || '')) || (an === 'value' && tok.n === 'input' && /^(submit|button|reset)$/.test(attr(tok, 'type') || '')))) {
                                var tr = translate(tm, av);
                                if (tr !== null) { tok.a[k][1] = tr; tok.a[k][2] = true; tok.d = true; } else if (i18n.collect) { missing(c, av); }
                            }
                        }
                    }
                }
            }
            if (!VOID[tok.n] && !tok.sc) { stack.push(tok); }
            if (inner[i] !== undefined && tok.end !== undefined && tok.end > i) { markGone(toks, i + 1, tok.end); }
        } else if (tok.t === 'c') {
            if (tok.n === 'head') { inHead = false; }
            for (j = stack.length - 1; j >= 0; j--) { if (stack[j].n === tok.n) { break; } }
            if (j >= 0) { stack.length = j; }
        } else if (tok.t === 'x' && !tok.gone) {
            if (tok.raw === 'textarea') { continue; }
            var s = tok.s, changed = false, t2;
            if (tm !== null && !noTranslate(stack)) {
                t2 = translate(tm, s);
                if (t2 !== null) { s = t2; changed = true; } else if (i18n.collect && tok.raw !== 'title') { missing(c, s); }
            }
            for (j = 0; j < reps.length; j++) { t2 = replaceAll(s, reps[j]); if (t2 !== s) { s = t2; changed = true; } }
            if (changed) { tok.s = s; }
        }
    }

    // The head: title, description, canonical, alternates, what performance adds.
    var headAdd = '', firstAdd = '';
    if (head >= 0) {
        if (headOps.title !== null) {
            var nt = esc(fill(headOps.title, c));
            if (titleAt >= 0 && toks[titleAt + 1] && toks[titleAt + 1].raw === 'title') { toks[titleAt + 1].s = nt; }
            else if (titleAt >= 0) { toks[titleAt].app = nt; }
            else { firstAdd += '<title>' + nt + '</title>'; }
        }
        var want = [], key, done = {};
        for (key in headOps.meta) { want.push(['name', key, headOps.meta[key]]); }
        for (key in headOps.prop) { want.push(['property', key, headOps.prop[key]]); }
        var canon = null;
        if (headOps.canonical) {
            var cm = headOps.canonical.mode, base = c.scheme + '://' + c.host, lp = c.lang && i18n ? '/' + c.lang + (c.path === '/' ? '/' : c.path) : c.path;
            canon = cm === 'noquery' ? base + lp : (cm === 'self' ? base + lp + (c.args ? '?' + c.args : '') : (cm === 'none' ? '' : fill(headOps.canonical.v, c)));
        }
        var seenCanon = false;
        for (i = head + 1; i < (headEnd < 0 ? n : headEnd); i++) {
            tok = toks[i];
            if (tok.t !== 'o' || tok.gone) { continue; }
            if (tok.n === 'meta') {
                for (j = 0; j < want.length; j++) {
                    if (attr(tok, want[j][0]) === want[j][1]) {
                        if (want[j][2] === null) { tok.gone = true; } else { setAttr(tok, 'content', fill(want[j][2], c)); }
                        done[j] = true;
                    }
                }
            } else if (tok.n === 'link' && attr(tok, 'rel') === 'canonical' && canon !== null) {
                if (canon === '' || seenCanon) { tok.gone = true; } else { setAttr(tok, 'href', canon); seenCanon = true; }
            } else if (tok.n === 'link' && attr(tok, 'rel') === 'alternate' && attr(tok, 'hreflang') !== undefined && i18n && i18n.alternates) { tok.gone = true; }
        }
        for (j = 0; j < want.length; j++) { if (!done[j] && want[j][2] !== null) { headAdd += '<meta ' + want[j][0] + '="' + escAttr(want[j][1]) + '" content="' + escAttr(fill(want[j][2], c)) + '">'; } }
        if (canon && !seenCanon) { headAdd += '<link rel="canonical" href="' + escAttr(canon) + '">'; }
        if (i18n && i18n.alternates) {
            var b2 = c.scheme + '://' + c.host, pth = c.path === '/' ? '/' : c.path;
            headAdd += '<link rel="alternate" hreflang="' + i18n.source + '" href="' + escAttr(b2 + c.path) + '">';
            for (j = 0; j < i18n.langs.length; j++) { headAdd += '<link rel="alternate" hreflang="' + i18n.langs[j] + '" href="' + escAttr(b2 + '/' + i18n.langs[j] + pth) + '">'; }
            headAdd += '<link rel="alternate" hreflang="x-default" href="' + escAttr(b2 + c.path) + '">';
        }
        for (j = 0; j < headOps.add.length; j++) { headAdd += fill(headOps.add[j], c); }
        if (perf && perf.critical) { firstAdd += '<style data-cipi-critical>' + perf.critical + '</style>'; }
        if (perf && perf.preconnect) { for (j = 0; j < origins.length; j++) { if (!haveHint[origins[j]]) { firstAdd += '<link rel="preconnect" href="' + escAttr(origins[j]) + '" crossorigin>'; } } }
        if (firstAdd) { toks[head].app = firstAdd + (toks[head].app || ''); }
        if (headAdd) { if (headEnd >= 0) { before[headEnd] = (before[headEnd] || '') + headAdd; } else { toks[head].app = (toks[head].app || '') + headAdd; } }
    }
    if (htmlTag >= 0) {
        var hl = headOps.lang !== null ? headOps.lang : (c.lang && i18n ? c.lang : null);
        if (hl !== null) { setAttr(toks[htmlTag], 'lang', hl); }
    }

    var out = [];
    for (i = 0; i < n; i++) {
        tok = toks[i];
        if (before[i]) { out.push(before[i]); }
        if (!tok.gone) {
            out.push(tok.t === 'o' ? serialize(tok) : tok.s);
            if (tok.t === 'o') {
                if (tok.app && (VOID[tok.n] || tok.sc)) { /* nothing goes inside an element that has no inside */ }
                else if (tok.pre) { out.push(tok.pre); }
                if (inner[i] !== undefined) { out.push(inner[i]); }
                if (tok.app && !VOID[tok.n] && !tok.sc) {
                    if (tok.n === 'head' || tok.n === 'title') { out.push(tok.app); }
                    else if (tok.end !== undefined && tok.end < n) { before[tok.end] = tok.app + (before[tok.end] || ''); }
                }
            }
        }
        if (after[i]) {
            // After an element is after its closing tag.
            var endAt = (tok.t === 'o' && tok.end !== undefined && tok.end > i && tok.end < n) ? tok.end : i;
            if (endAt === i) { out.push(after[i]); } else { after[endAt] = after[i] + (after[endAt] && endAt !== i ? after[endAt] : ''); toks[endAt].keepAfter = true; }
        }
    }
    return out.join('');
}

function markGone(toks, from, to) { for (var i = from; i < to && i < toks.length; i++) { toks[i].gone = true; } }
function idx(tok, name) { for (var i = 0; i < tok.a.length; i++) { if (tok.a[i][0] === name) { return i; } } return -1; }
function noTranslate(stack) { for (var i = stack.length - 1; i >= 0; i--) { if (stack[i].nt) { return true; } } return false; }
function containsAny(s, list) { for (var i = 0; i < list.length; i++) { if (s.indexOf(list[i]) >= 0) { return true; } } return false; }
function originOf(u) { var m = /^(https?:)?\/\/[^\/?#]+/.exec(u || ''); return m ? (m[1] ? m[0] : 'https:' + m[0]) : ''; }
function classes(cur, add, del) {
    var list = cur.split(/\s+/).filter(function (x) { return x; }), i;
    if (del) { list = list.filter(function (x) { return del.indexOf(x) < 0; }); }
    if (add) { for (i = 0; i < add.length; i++) { if (list.indexOf(add[i]) < 0) { list.push(add[i]); } } }
    return list.join(' ');
}
function replaceAll(s, op) {
    if (!op.a) { return s; }
    if (!op.ci) { return s.split(op.a).join(op.b); }
    var low = s.toLowerCase(), needle = op.a.toLowerCase(), out = '', at = 0, hit;
    while ((hit = low.indexOf(needle, at)) >= 0) { out += s.substring(at, hit) + op.b; at = hit + needle.length; }
    return out + s.substring(at);
}

// Texts that had no translation, for whoever holds the app's key (cipi optimizer missing).
function missingList(r) {
    var app = r.variables.cipi_opt_app, set = app ? globalThis['cipi_opt_' + app] : null;
    if (!set || !set.key || r.headersIn['X-Cipi-Optimizer'] !== 'missing:' + set.key) { r.return(404); return; }
    var out = [], d = ngx.shared && ngx.shared.cipi_opt_missing, keys, i, p;
    if (d) {
        keys = d.keys(5000);
        for (i = 0; i < keys.length; i++) {
            p = keys[i].split('\n');
            if (p[0] === app) { out.push({ lang: p[1], text: p[2] }); if (r.args.clear) { d.delete(keys[i]); } }
        }
    }
    r.headersOut['Content-Type'] = 'application/json';
    r.return(200, JSON.stringify(out));
}

export default { header, body, missingList };
