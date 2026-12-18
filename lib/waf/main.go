// cipi-waf — the web application firewall of a Cipi server.
//
// One small daemon next to nginx. It holds one OWASP Coraza engine per app,
// each with the OWASP Core Rule Set compiled into this binary, and answers
// one question for nginx: may this request go on?
//
// nginx sends it the request as the client sent it — method, URI, headers and
// body — from a named location (lib/shield.sh writes it), with three headers
// of its own that a client cannot forge, because nginx sets them last:
//
//	X-Cipi-Waf-App     the app, which chooses the engine and its settings
//	X-Cipi-Waf-Client  the address of the client, as nginx knows it
//	X-Cipi-Waf-Scheme  http or https
//
// The answer is a verdict, never the page:
//
//	200 + X-Accel-Redirect: @cipi_waf_ok   go on: nginx serves the request itself
//	403 + a short page                     refused (mode "block" only)
//
// So the app's own configuration — its PHP-FPM pool, its page cache, its
// rules — is exactly what it is without a WAF: this program is never between
// nginx and the app, and when it is not running nginx goes on without it.
//
// Settings are one JSON file per app in the configuration directory
// (/etc/cipi/waf/apps/<app>.json), written by `cipi shield`. They are data,
// not rules: a mode, a paranoia level, a threshold and exclusions made of
// numbers and paths. The rule language is written here, from values checked
// here, so nothing in a settings file can become a directive of its own.
//
// SIGHUP reads the settings again; an app whose new settings do not make an
// engine keeps the one it had. `cipi-waf -check` builds every engine and says
// what is wrong, without listening.
package main

import (
	"context"
	"crypto/rand"
	_ "embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"mime"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"runtime/debug"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	coreruleset "github.com/corazawaf/coraza-coreruleset/v4"
	wasilibs "github.com/corazawaf/coraza-wasilibs"
	"github.com/corazawaf/coraza/v3"
	"github.com/corazawaf/coraza/v3/types"
)

// version is the version of this program, not of Cipi: it changes when the
// daemon or what is compiled into it does.
const version = "1.0.0"

//go:embed plugins/wordpress-rule-exclusions-config.conf
var wordpressConfig string

//go:embed plugins/wordpress-rule-exclusions-before.conf
var wordpressBefore string

// Exclusion takes a rule out: everywhere, under a path, for one parameter, or
// for one parameter under a path. The way a false positive is answered.
type Exclusion struct {
	Rule  int    `json:"rule"`
	Path  string `json:"path,omitempty"`
	Param string `json:"param,omitempty"`
}

// Settings of one app, as `cipi shield <app> waf …` writes them.
type Settings struct {
	App       string `json:"app"`
	Mode      string `json:"mode"`      // block | detect
	Paranoia  int    `json:"paranoia"`  // 1–4
	Threshold int    `json:"threshold"` // inbound anomaly score that blocks
	Preset    string `json:"preset"`    // "" | wordpress
	// How much of a body is read. A form, a JSON or an XML document up to
	// BodyLimit; a multipart upload (whose files are not read, only their
	// names and the other fields) up to UploadLimit. See inspectable().
	BodyLimit   int64       `json:"body_limit"`
	UploadLimit int64       `json:"upload_limit"`
	Oversize    string      `json:"oversize"` // pass | block: a body larger than what is read
	Exclusions  []Exclusion `json:"exclusions"`
}

var (
	appRe   = regexp.MustCompile(`^[a-z][a-z0-9]{2,31}$`)
	pathRe  = regexp.MustCompile(`^/[A-Za-z0-9._~%/-]{0,199}\*?$`)
	paramRe = regexp.MustCompile(`^[A-Za-z0-9_.\[\]-]{1,64}$`)
)

func (s *Settings) normalize() error {
	if !appRe.MatchString(s.App) {
		return fmt.Errorf("app: %q is not an app name", s.App)
	}
	switch s.Mode {
	case "block", "detect":
	default:
		return fmt.Errorf("mode: %q (block or detect)", s.Mode)
	}
	if s.Paranoia == 0 {
		s.Paranoia = 1
	}
	if s.Paranoia < 1 || s.Paranoia > 4 {
		return fmt.Errorf("paranoia: %d (1 to 4)", s.Paranoia)
	}
	if s.Threshold == 0 {
		s.Threshold = 5
	}
	if s.Threshold < 1 || s.Threshold > 1000 {
		return fmt.Errorf("threshold: %d (1 to 1000)", s.Threshold)
	}
	switch s.Preset {
	case "", "wordpress":
	default:
		return fmt.Errorf("preset: %q (wordpress, or none)", s.Preset)
	}
	if s.BodyLimit == 0 {
		s.BodyLimit = 128 << 10
	}
	if s.BodyLimit < 8<<10 || s.BodyLimit > 16<<20 {
		return fmt.Errorf("body_limit: %d (8 KB to 16 MB)", s.BodyLimit)
	}
	if s.UploadLimit == 0 {
		s.UploadLimit = 32 << 20
	}
	if s.UploadLimit < s.BodyLimit || s.UploadLimit > 1<<30 {
		return fmt.Errorf("upload_limit: %d (body_limit to 1 GB)", s.UploadLimit)
	}
	switch s.Oversize {
	case "":
		s.Oversize = "pass"
	case "pass", "block":
	default:
		return fmt.Errorf("oversize: %q (pass or block)", s.Oversize)
	}
	if len(s.Exclusions) > 200 {
		return fmt.Errorf("exclusions: %d (200 at most)", len(s.Exclusions))
	}
	for i, e := range s.Exclusions {
		if e.Rule < 1 || e.Rule > 9999999 {
			return fmt.Errorf("exclusions[%d]: rule %d is not a rule id", i, e.Rule)
		}
		if e.Path != "" && !pathRe.MatchString(e.Path) {
			return fmt.Errorf("exclusions[%d]: path %q", i, e.Path)
		}
		if e.Param != "" && !paramRe.MatchString(e.Param) {
			return fmt.Errorf("exclusions[%d]: param %q", i, e.Param)
		}
	}
	return nil
}

// directives writes the rule language for one app. Every value that reaches a
// directive has passed normalize(): integers, and paths and names of a fixed
// alphabet that has no quote, no space and no backslash in it.
func (s *Settings) directives() string {
	var b strings.Builder
	w := func(format string, a ...any) { fmt.Fprintf(&b, format+"\n", a...) }

	w("Include @coraza.conf-recommended")
	w("SecRequestBodyAccess On")
	// This program decides how much of a body the engine is given
	// (inspectable): the engine's own limit only has to be above it.
	w("SecRequestBodyLimit %d", s.UploadLimit+(1<<20))
	w("SecRequestBodyLimitAction ProcessPartial")
	w("SecResponseBodyAccess Off")
	w("SecAuditEngine Off")
	w("Include @crs-setup.conf.example")
	w(`SecAction "id:9500001,phase:1,pass,t:none,nolog,setvar:tx.blocking_paranoia_level=%d,setvar:tx.detection_paranoia_level=%d"`, s.Paranoia, s.Paranoia)
	w(`SecAction "id:9500002,phase:1,pass,t:none,nolog,setvar:tx.inbound_anomaly_score_threshold=%d"`, s.Threshold)
	// The Core Rule Set allows GET, HEAD, POST and OPTIONS until told otherwise:
	// a Laravel or Symfony app answers PUT, PATCH and DELETE too.
	w(`SecAction "id:9500003,phase:1,pass,t:none,nolog,setvar:'tx.allowed_methods=GET HEAD POST OPTIONS PUT PATCH DELETE'"`)
	// And these bodies besides forms, JSON and XML: a file sent as it is, a
	// beacon, a JSON:API document, a browser's own reports.
	w(`SecAction "id:9500004,phase:1,pass,t:none,nolog,setvar:'tx.allowed_request_content_type=|application/x-www-form-urlencoded| |multipart/form-data| |multipart/related| |text/xml| |application/xml| |application/soap+xml| |application/json| |application/cloudevents+json| |application/cloudevents-batch+json| |application/octet-stream| |text/plain| |application/vnd.api+json| |application/csp-report| |application/reports+json|'"`)

	// Before the rules: what applies under a path is decided per request.
	id := 9500100
	var after []string
	for _, e := range s.Exclusions {
		switch {
		case e.Path == "" && e.Param == "":
			after = append(after, fmt.Sprintf("SecRuleRemoveById %d", e.Rule))
		case e.Path == "":
			after = append(after, fmt.Sprintf(`SecRuleUpdateTargetById %d "!ARGS:%s"`, e.Rule, e.Param))
		default:
			op, val := "@streq", e.Path
			if strings.HasSuffix(e.Path, "*") {
				op, val = "@beginsWith", strings.TrimSuffix(e.Path, "*")
			}
			ctl := fmt.Sprintf("ctl:ruleRemoveById=%d", e.Rule)
			if e.Param != "" {
				ctl = fmt.Sprintf("ctl:ruleRemoveTargetById=%d;ARGS:%s", e.Rule, e.Param)
			}
			w(`SecRule REQUEST_FILENAME "%s %s" "id:%d,phase:1,pass,t:none,nolog,%s"`, op, val, id, ctl)
			id++
		}
	}
	if s.Preset == "wordpress" {
		b.WriteString(wordpressConfig)
		b.WriteString("\n")
		b.WriteString(wordpressBefore)
		b.WriteString("\n")
	}
	w("Include @owasp_crs/*.conf")
	for _, line := range after {
		w("%s", line)
	}
	if s.Mode == "block" {
		w("SecRuleEngine On")
	} else {
		w("SecRuleEngine DetectionOnly")
	}
	return b.String()
}

type counters struct {
	requests, blocked, flagged, errors, oversized atomic.Int64
	nanos                                         atomic.Int64
}

// inspectable says how much of a body the engine is given, by what the body
// is. limit < 0: none of it — it is larger than a parser can be given whole.
//
//	multipart   the whole of it up to UploadLimit: the files inside are not
//	            read, the fields and the file names are
//	form        the first BodyLimit bytes: a form cut short is still a form
//	JSON, XML   the whole of it up to BodyLimit: half a document does not parse
//	other       none of it. A file sent as it is, plain text, a binary PUT:
//	            there is no parser for them, and rules written for form fields
//	            read over random bytes find attacks in every upload. Their
//	            URI and headers are judged like any request's.
func (s *Settings) inspectable(contentType string, length int64) (limit int64, oversized bool) {
	media, _, _ := mime.ParseMediaType(contentType)
	switch {
	case strings.HasPrefix(media, "multipart/"):
		if length > s.UploadLimit {
			return -1, true
		}
		return s.UploadLimit, false
	case media == "application/x-www-form-urlencoded":
		return s.BodyLimit, length > s.BodyLimit
	case strings.HasSuffix(media, "json") || strings.HasSuffix(media, "xml"):
		if length > s.BodyLimit {
			return -1, true
		}
		return s.BodyLimit, false
	default:
		return -1, false
	}
}

type engine struct {
	settings Settings
	waf      coraza.WAF
	stats    *counters
	loaded   time.Time
}

type server struct {
	configDir string
	logDir    string
	started   time.Time

	mu      sync.RWMutex
	engines map[string]*engine
	stats   map[string]*counters // kept across reloads

	logMu sync.Mutex
}

func build(s Settings) (coraza.WAF, error) {
	return coraza.NewWAF(coraza.NewWAFConfig().
		WithRootFS(coreruleset.FS).
		WithDirectives(s.directives()))
}

func readSettings(file string) (Settings, error) {
	var s Settings
	raw, err := os.ReadFile(file)
	if err != nil {
		return s, err
	}
	dec := json.NewDecoder(strings.NewReader(string(raw)))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&s); err != nil {
		return s, err
	}
	if want := strings.TrimSuffix(filepath.Base(file), ".json"); s.App != want {
		return s, fmt.Errorf("app %q in a file named for %q", s.App, want)
	}
	return s, s.normalize()
}

// load builds an engine for every settings file. With keep, an app whose
// settings fail keeps the engine it had: a reload never leaves an app that
// was protected without protection because of a typo.
func (srv *server) load(keep bool) (problems []string) {
	files, _ := filepath.Glob(filepath.Join(srv.configDir, "apps", "*.json"))
	sort.Strings(files)
	next := make(map[string]*engine, len(files))

	srv.mu.RLock()
	prev := srv.engines
	srv.mu.RUnlock()

	for _, file := range files {
		name := strings.TrimSuffix(filepath.Base(file), ".json")
		s, err := readSettings(file)
		var waf coraza.WAF
		if err == nil {
			waf, err = build(s)
		}
		if err != nil {
			problems = append(problems, fmt.Sprintf("%s: %v", name, err))
			if keep && prev[name] != nil {
				next[name] = prev[name]
			}
			continue
		}
		srv.mu.Lock()
		if srv.stats[name] == nil {
			srv.stats[name] = &counters{}
		}
		st := srv.stats[name]
		srv.mu.Unlock()
		next[name] = &engine{settings: s, waf: waf, stats: st, loaded: time.Now()}
	}
	srv.mu.Lock()
	srv.engines = next
	srv.mu.Unlock()
	return problems
}

func txID() string {
	var b [8]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}

type ruleHit struct {
	ID       int    `json:"id"`
	Message  string `json:"msg"`
	Severity string `json:"severity"`
	Data     string `json:"data,omitempty"`
}

type event struct {
	Time   string    `json:"time"`
	App    string    `json:"app"`
	ID     string    `json:"id"`
	Action string    `json:"action"` // blocked | would-block | flagged
	IP     string    `json:"ip"`
	Method string    `json:"method"`
	Host   string    `json:"host"`
	URI    string    `json:"uri"`
	Agent  string    `json:"agent,omitempty"`
	Score  int       `json:"score"`
	Rules  []ruleHit `json:"rules"`
}

func clip(s string, n int) string {
	s = strings.Map(func(r rune) rune {
		if r < 0x20 || r == 0x7f {
			return ' '
		}
		return r
	}, s)
	if len(s) > n {
		return s[:n] + "…"
	}
	return s
}

// The rule that adds up the score and blocks: its presence says "this request
// reached the threshold", in both modes.
const ruleInboundBlocking = 949110

var scoreRe = regexp.MustCompile(`Total (?:Inbound )?Score: (\d+)`)

func (srv *server) record(ev event) {
	line, err := json.Marshal(ev)
	if err != nil {
		return
	}
	srv.logMu.Lock()
	defer srv.logMu.Unlock()
	// Opened for each event: there are few, and whoever rotates the file
	// needs no signal.
	f, err := os.OpenFile(filepath.Join(srv.logDir, ev.App+".jsonl"), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o640)
	if err != nil {
		return
	}
	defer f.Close()
	_, _ = f.Write(append(line, '\n'))
}

func pass(w http.ResponseWriter) {
	w.Header().Set("X-Accel-Redirect", "@cipi_waf_ok")
	w.WriteHeader(http.StatusOK)
}

const blockedPage = `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="robots" content="noindex"><title>Request blocked</title>
<body style="font:16px/1.5 system-ui,sans-serif;max-width:34rem;margin:15vh auto;padding:0 1.5rem;color:#1f2933">
<h1 style="font-size:1.4rem">Request blocked</h1>
<p>This request looked like an attack and was not passed to the site.</p>
<p style="color:#667">If you think this is a mistake, send this reference to the site's owner: <code>%s</code></p>
</body></html>
`

func (srv *server) verdict(w http.ResponseWriter, r *http.Request) {
	app := r.Header.Get("X-Cipi-Waf-App")
	if app == "" {
		srv.status(w, r)
		return
	}
	srv.mu.RLock()
	eng := srv.engines[app]
	srv.mu.RUnlock()
	if eng == nil {
		// nginx asks for an app this daemon has no settings for (it was just
		// turned off, or a reload is a moment behind): the request goes on.
		_, _ = io.Copy(io.Discard, r.Body)
		pass(w)
		return
	}

	// `cipi shield <app> waf test` asks on the socket itself and wants the
	// reasons, not a verdict for nginx. nginx empties this header on what it
	// sends, so a client cannot ask.
	explain := r.Header.Get("X-Cipi-Waf-Explain") == "1"

	start := time.Now()
	if !explain {
		eng.stats.requests.Add(1)
	}
	id := txID()

	defer func() {
		if !explain {
			eng.stats.nanos.Add(int64(time.Since(start)))
		}
		if rec := recover(); rec != nil {
			// A request that breaks the engine is not a reason to break the site.
			eng.stats.errors.Add(1)
			log.Printf("%s: panic on %s %s: %v\n%s", app, r.Method, clip(r.URL.Path, 120), rec, debug.Stack())
			pass(w)
		}
	}()

	client := r.Header.Get("X-Cipi-Waf-Client")
	if net.ParseIP(client) == nil {
		client = "0.0.0.0"
	}
	scheme := r.Header.Get("X-Cipi-Waf-Scheme")
	port := 80
	if scheme == "https" {
		port = 443
	}

	tx := eng.waf.NewTransactionWithID(id)
	defer func() {
		tx.ProcessLogging()
		_ = tx.Close()
	}()

	tx.ProcessConnection(client, 0, "127.0.0.1", port)
	tx.ProcessURI(r.URL.RequestURI(), r.Method, r.Proto)
	tx.SetServerName(r.Host)
	tx.AddRequestHeader("Host", r.Host)
	for name, values := range r.Header {
		if strings.HasPrefix(name, "X-Cipi-Waf-") {
			continue // ours, not the client's
		}
		for _, v := range values {
			tx.AddRequestHeader(name, v)
		}
	}
	if te := r.TransferEncoding; len(te) > 0 {
		tx.AddRequestHeader("Transfer-Encoding", te[0])
	}

	it := tx.ProcessRequestHeaders()
	oversized := false
	if it == nil && tx.IsRequestBodyAccessible() && r.Body != nil && r.Body != http.NoBody {
		// nginx has the whole body before it asks, so the length is known.
		var limit int64
		limit, oversized = eng.settings.inspectable(r.Header.Get("Content-Type"), r.ContentLength)
		if limit > 0 {
			var err error
			it, _, err = tx.ReadRequestBodyFrom(io.LimitReader(r.Body, limit))
			if err != nil {
				eng.stats.errors.Add(1)
			}
		}
	}
	if it == nil {
		var err error
		it, err = tx.ProcessRequestBody()
		if err != nil {
			eng.stats.errors.Add(1)
		}
	}
	// nginx sends the whole body whatever was read of it.
	_, _ = io.Copy(io.Discard, r.Body)

	hits := []ruleHit{}
	reached := false
	score := 0
	for _, mr := range tx.MatchedRules() {
		if mr.Message() == "" {
			continue
		}
		rid := mr.Rule().ID()
		if rid >= 900000 && rid < 910000 {
			continue // the rule set setting itself up, not a finding
		}
		if rid == ruleInboundBlocking {
			reached = true
			if m := scoreRe.FindStringSubmatch(mr.Message() + " " + mr.Data()); m != nil {
				score, _ = strconv.Atoi(m[1])
			}
			continue
		}
		if len(hits) < 20 {
			hits = append(hits, ruleHit{ID: rid, Message: clip(mr.Message(), 160), Severity: mr.Rule().Severity().String(), Data: clip(mr.Data(), 200)})
		}
	}

	blocked := it != nil && eng.settings.Mode == "block"
	if explain {
		over := oversized && eng.settings.Oversize == "block"
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"app": app, "mode": eng.settings.Mode, "blocked": blocked || (over && eng.settings.Mode == "block"),
			"would_block": reached || it != nil || over, "score": score, "threshold": eng.settings.Threshold,
			"oversized": oversized, "rules": hits, "ms": float64(time.Since(start).Microseconds()) / 1000,
		})
		return
	}
	if oversized {
		eng.stats.oversized.Add(1)
		if eng.settings.Oversize == "block" && !blocked {
			// An app that never receives large bodies can refuse them: what
			// is not read cannot be judged.
			hits = append(hits, ruleHit{ID: 9500900, Message: "Request body larger than the WAF reads", Severity: "warning", Data: fmt.Sprintf("%d bytes", r.ContentLength)})
			if eng.settings.Mode == "block" {
				blocked = true
				it = &types.Interruption{RuleID: 9500900, Action: "deny", Status: http.StatusRequestEntityTooLarge}
			} else {
				reached = true
			}
		}
	}
	if len(hits) > 0 || blocked {
		action := "flagged"
		switch {
		case blocked:
			action = "blocked"
			eng.stats.blocked.Add(1)
		case reached:
			action = "would-block"
			eng.stats.flagged.Add(1)
		default:
			eng.stats.flagged.Add(1)
		}
		srv.record(event{
			Time: time.Now().UTC().Format(time.RFC3339), App: app, ID: id, Action: action, IP: client,
			Method: r.Method, Host: clip(r.Host, 120), URI: clip(r.URL.RequestURI(), 300),
			Agent: clip(r.UserAgent(), 160), Score: score, Rules: hits,
		})
	}

	if blocked {
		status := it.Status
		if status < 400 || status > 599 {
			status = http.StatusForbidden
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Cipi-Waf", "blocked")
		w.Header().Set("X-Cipi-Waf-Id", id)
		w.WriteHeader(status)
		if r.Method != http.MethodHead {
			fmt.Fprintf(w, blockedPage, id)
		}
		return
	}
	pass(w)
}

// status answers a request without the app header: only something on this
// machine that can open the socket sends one (`cipi waf status`).
func (srv *server) status(w http.ResponseWriter, _ *http.Request) {
	type appStatus struct {
		Mode       string  `json:"mode"`
		Paranoia   int     `json:"paranoia"`
		Threshold  int     `json:"threshold"`
		Preset     string  `json:"preset"`
		Exclusions int     `json:"exclusions"`
		Loaded     string  `json:"loaded"`
		Requests   int64   `json:"requests"`
		Blocked    int64   `json:"blocked"`
		Flagged    int64   `json:"flagged"`
		Errors     int64   `json:"errors"`
		Oversized  int64   `json:"oversized"`
		BodyLimit  int64   `json:"body_limit"`
		Upload     int64   `json:"upload_limit"`
		Oversize   string  `json:"oversize"`
		AvgMs      float64 `json:"avg_ms"`
	}
	out := struct {
		Version string               `json:"version"`
		Coraza  string               `json:"coraza"`
		CRS     string               `json:"crs"`
		Started string               `json:"started"`
		Apps    map[string]appStatus `json:"apps"`
	}{Version: version, Started: srv.started.UTC().Format(time.RFC3339), Apps: map[string]appStatus{}}
	out.Coraza, out.CRS = moduleVersions()

	srv.mu.RLock()
	for name, e := range srv.engines {
		n := e.stats.requests.Load()
		avg := 0.0
		if n > 0 {
			avg = float64(e.stats.nanos.Load()) / float64(n) / 1e6
		}
		out.Apps[name] = appStatus{
			Mode: e.settings.Mode, Paranoia: e.settings.Paranoia, Threshold: e.settings.Threshold, Preset: e.settings.Preset,
			Exclusions: len(e.settings.Exclusions), Loaded: e.loaded.UTC().Format(time.RFC3339),
			Requests: n, Blocked: e.stats.blocked.Load(), Flagged: e.stats.flagged.Load(), Errors: e.stats.errors.Load(),
			Oversized: e.stats.oversized.Load(), BodyLimit: e.settings.BodyLimit, Upload: e.settings.UploadLimit, Oversize: e.settings.Oversize,
			AvgMs: float64(int(avg*100)) / 100,
		}
	}
	srv.mu.RUnlock()
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(out)
}

func moduleVersions() (coraza, crs string) {
	info, ok := debug.ReadBuildInfo()
	if !ok {
		return "", ""
	}
	for _, dep := range info.Deps {
		switch dep.Path {
		case "github.com/corazawaf/coraza/v3":
			coraza = strings.TrimPrefix(dep.Version, "v")
		case "github.com/corazawaf/coraza-coreruleset/v4":
			crs = strings.TrimPrefix(dep.Version, "v")
		}
	}
	return coraza, crs
}

func init() { wasilibs.RegisterRX() }

func main() {
	var (
		socket    = flag.String("socket", "/run/cipi-waf/waf.sock", "unix socket nginx connects to")
		configDir = flag.String("config", "/etc/cipi/waf", "directory with apps/<app>.json")
		logDir    = flag.String("log", "/var/log/cipi/waf", "directory of the events, one file per app")
		check     = flag.Bool("check", false, "build every engine, say what is wrong, and exit")
		showVer   = flag.Bool("version", false, "print the versions and exit")
	)
	flag.Parse()
	log.SetFlags(0)

	if *showVer {
		c, r := moduleVersions()
		fmt.Printf("cipi-waf %s (coraza %s, crs %s)\n", version, c, r)
		return
	}

	srv := &server{configDir: *configDir, logDir: *logDir, started: time.Now(), engines: map[string]*engine{}, stats: map[string]*counters{}}

	if *check {
		problems := srv.load(false)
		for _, p := range problems {
			fmt.Fprintln(os.Stderr, p)
		}
		if len(problems) > 0 {
			os.Exit(1)
		}
		fmt.Printf("ok: %d app(s)\n", len(srv.engines))
		return
	}

	for _, p := range srv.load(false) {
		log.Printf("not loaded — %s", p)
	}
	log.Printf("cipi-waf %s: %d app(s)", version, len(srv.engines))

	if err := os.MkdirAll(*logDir, 0o750); err != nil {
		log.Printf("events will not be written: %v", err)
	}
	_ = os.Remove(*socket)
	ln, err := net.Listen("unix", *socket)
	if err != nil {
		log.Fatalf("listen %s: %v", *socket, err)
	}
	// nginx's workers are in this process's group (the unit sets it).
	if err := os.Chmod(*socket, 0o660); err != nil {
		log.Fatalf("chmod %s: %v", *socket, err)
	}

	httpSrv := &http.Server{
		Handler:           http.HandlerFunc(srv.verdict),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       60 * time.Second,
		WriteTimeout:      15 * time.Second,
		IdleTimeout:       75 * time.Second,
		MaxHeaderBytes:    64 << 10,
		ErrorLog:          log.New(io.Discard, "", 0),
	}

	sig := make(chan os.Signal, 2)
	signal.Notify(sig, syscall.SIGHUP, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		for s := range sig {
			if s == syscall.SIGHUP {
				problems := srv.load(true)
				for _, p := range problems {
					log.Printf("kept as it was — %s", p)
				}
				srv.mu.RLock()
				n := len(srv.engines)
				srv.mu.RUnlock()
				log.Printf("reloaded: %d app(s)", n)
				continue
			}
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			_ = httpSrv.Shutdown(ctx)
			cancel()
			return
		}
	}()

	if err := httpSrv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Fatal(err)
	}
}
