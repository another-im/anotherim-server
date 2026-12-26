// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	_ "embed"
	"encoding/base64"
	"encoding/json"
	"errors"
	"html/template"
	"log/slog"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"sync"
	"time"

	"golang.org/x/oauth2"
)

// Web is the pages a person sees and, on a listener of its own, what the
// disk asks. No session is kept: a visit goes through the provider, and
// what one page must know of the one before is sealed in a cookie or in the
// page's form, both good for ten minutes.
type Web struct {
	Desk     *Desk
	Provider *Provider
	Keys     *Keys
	Domain   string
	Mail     string // the mail host's name, empty without mail
	Disk     string // https://cloud.<domain>, empty without the disk
	DiskAuth string // what the disk shows
	MailAuth string // and the mail host, which may ask about the people alone
	Log      *slog.Logger

	mu    sync.Mutex
	codes map[string]diskCode
}

const (
	cookie  = "__Host-sso"
	pageFor = 10 * time.Minute
	diskFor = time.Minute
)

// visit is what the cookie holds while the browser is at the provider.
type visit struct {
	State, Nonce, Verifier string
	DiskState, DiskProof   string
	Began, Until           time.Time
	Login                  bool // the password was asked for (prompt=login)
}

// ticket is what a page's form holds: whose page it is, and the cookie it
// was given with.
type ticket struct {
	Key, Cookie string
	Until       time.Time
}

// diskCode is what the browser carries to the disk.
type diskCode struct {
	name, mark, holder, proof string
	since, made               int
	handed                    bool
	until                     time.Time
}

//go:embed page.html
var pageText string
var page = template.Must(template.New("page").Parse(pageText))

type view struct {
	Domain, Title, Text string
	Start, Again        bool // the button to the provider; again: which must ask for the password
	Subject             string
	Address, Password   string
	Mail, Disk          string
	LinkName, Ticket    string
	Wrong               bool
}

func (w *Web) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", func(rw http.ResponseWriter, _ *http.Request) {
		w.show(rw, http.StatusOK, view{Title: "Your account", Start: true})
	})
	mux.HandleFunc("GET /start", w.start)
	mux.HandleFunc("GET /disk", w.start)
	mux.HandleFunc("GET /back", w.back)
	mux.HandleFunc("POST /link", w.link)
	mux.HandleFunc("POST /new-password", w.newPassword)
	mux.HandleFunc("/", func(rw http.ResponseWriter, _ *http.Request) {
		w.show(rw, http.StatusNotFound, view{Title: "There is no such page", Start: true})
	})
	cross := http.NewCrossOriginProtection()
	return cross.Handler(http.HandlerFunc(func(rw http.ResponseWriter, r *http.Request) {
		h := rw.Header()
		h.Set("Content-Security-Policy", "default-src 'none'; style-src 'sha256-"+styleHash+"'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'")
		h.Set("Cache-Control", "no-store")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Strict-Transport-Security", "max-age=31536000")
		r.Body = http.MaxBytesReader(rw, r.Body, 8<<10)
		mux.ServeHTTP(rw, r)
	}))
}

// the page's one style, which the policy names by its hash
var styleHash = func() string {
	_, rest, _ := strings.Cut(pageText, "<style>")
	style, _, _ := strings.Cut(rest, "</style>")
	sum := sha256.Sum256([]byte(style))
	return base64.StdEncoding.EncodeToString(sum[:])
}()

func (w *Web) show(rw http.ResponseWriter, code int, v view) {
	v.Domain = w.Domain
	rw.Header().Set("Content-Type", "text/html; charset=utf-8")
	rw.WriteHeader(code)
	if err := page.Execute(rw, v); err != nil {
		w.Log.Error("page", "err", err)
	}
}

func setCookie(rw http.ResponseWriter, value string) {
	c := &http.Cookie{Name: cookie, Value: value, Path: "/", Secure: true, HttpOnly: true, SameSite: http.SameSiteLaxMode, MaxAge: int(pageFor.Seconds())}
	if value == "" {
		c.MaxAge = -1
	}
	rw.Header().Set("Set-Cookie", c.String()) // the only one there is: the last word counts
}

func (w *Web) seal(purpose string, v any) string {
	b, _ := json.Marshal(v)
	return w.Keys.Seal(purpose, b)
}

func (w *Web) unseal(purpose, sealed string, v any) error {
	b, err := w.Keys.Unseal(purpose, sealed)
	if err != nil {
		return err
	}
	return json.Unmarshal(b, v)
}

func same(a, b string) bool { return subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1 }

var diskWord = regexp.MustCompile(`^[A-Za-z0-9_-]{32,128}$`)

// start sends the browser to the provider; /disk is the disk's way in, with
// a state of the disk's and the hash of a word only the disk's own session
// knows (as in RFC 7636).
func (w *Web) start(rw http.ResponseWriter, r *http.Request) {
	v := visit{State: randomText(16), Nonce: randomText(16), Verifier: oauth2.GenerateVerifier(), Began: time.Now(), Until: time.Now().Add(pageFor)}
	if r.URL.Path == "/disk" {
		v.DiskState, v.DiskProof = r.FormValue("state"), r.FormValue("proof")
		if w.Disk == "" || !diskWord.MatchString(v.DiskState) || !diskWord.MatchString(v.DiskProof) {
			w.show(rw, http.StatusBadRequest, view{Title: "This link does not work", Start: true})
			return
		}
	}
	to, err := w.Provider.SignIn(v.State, v.Nonce, v.Verifier, v.DiskState == "", r.FormValue("again") != "")
	if err != nil {
		w.Log.Error("the provider cannot be reached", "err", err)
		w.show(rw, http.StatusBadGateway, view{Title: "The sign-in service does not answer", Text: "Your programs go on working with the password they have. Try this page again later."})
		return
	}
	v.Login = r.FormValue("again") != ""
	setCookie(rw, w.seal("visit", v))
	http.Redirect(rw, r, to, http.StatusSeeOther)
}

func (w *Web) back(rw http.ResponseWriter, r *http.Request) {
	var v visit
	c, err := r.Cookie(cookie)
	if err == nil {
		err = w.unseal("visit", c.Value, &v)
	}
	setCookie(rw, "") // once
	if err != nil || time.Now().After(v.Until) || !same(v.State, r.FormValue("state")) {
		w.show(rw, http.StatusBadRequest, view{Title: "Please sign in again", Text: "This sign-in took too long, or was not begun in this browser.", Start: true})
		return
	}
	if e := r.FormValue("error"); e != "" || r.FormValue("code") == "" {
		w.Log.Info("the provider sent somebody back without a sign-in", "error", clip(e))
		w.show(rw, http.StatusForbidden, view{Title: "You were not signed in", Start: true})
		return
	}
	id, err := w.Provider.Redeem(r.Context(), r.FormValue("code"), v.Nonce, v.Verifier)
	if err != nil {
		w.Log.Warn("a sign-in was refused", "err", err)
		w.show(rw, http.StatusForbidden, view{Title: "Please sign in again", Text: "The sign-in service did not confirm this sign-in.", Start: true})
		return
	}
	// (one that does not say when, as the standard has it, is taken at its word)
	if at := id.signedIn(); v.DiskState == "" && !at.IsZero() && at.Before(v.Began.Add(-freshFor-time.Minute)) {
		if v.Login {
			w.Log.Error("nobody gets past `sign in once more`: the provider heeds neither max_age nor prompt=login, and says that the person signed in long ago (auth_time)", "auth_time", at, "subject", id.Subject)
		}
		w.show(rw, http.StatusForbidden, view{Title: "Please sign in once more", Text: "The next page shows a password that lasts. The sign-in service let you through by a sign-in of a while ago.", Start: true, Again: true})
		return
	}
	// what is begun is ended, also when the browser goes away: a reload in the middle must not leave half an account
	p, err := w.Desk.Arrive(context.WithoutCancel(r.Context()), id)
	if err != nil {
		w.failed(rw, err, personKey(id.Issuer, id.Subject), id.Subject)
		return
	}
	if v.DiskState != "" {
		http.Redirect(rw, r, w.Disk+"/index.php/apps/anotherim/sso/back?"+
			url.Values{"state": {v.DiskState}, "code": {w.diskCode(p, v.DiskProof)}}.Encode(), http.StatusSeeOther)
		return
	}
	w.account(rw, p)
}

func (w *Web) diskCode(p *Person, proof string) string {
	code := randomText(32)
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.codes == nil {
		w.codes = map[string]diskCode{}
	}
	for k, c := range w.codes {
		if time.Now().After(c.until) {
			delete(w.codes, k)
		}
	}
	w.codes[code] = diskCode{name: p.Name, mark: w.Keys.Mark(p), holder: p.holder(), since: p.Count, made: p.Made, handed: p.Handed, proof: proof, until: time.Now().Add(diskFor)}
	return code
}

// form makes the cookie and the hidden field that belong to one another.
func (w *Web) form(rw http.ResponseWriter, key string) string {
	word := randomText(16)
	setCookie(rw, word)
	return w.seal("ticket", ticket{Key: key, Cookie: word, Until: time.Now().Add(pageFor)})
}

// posted gives the person a form is of; empty when it is not good.
func (w *Web) posted(r *http.Request) string {
	var t ticket
	c, err := r.Cookie(cookie)
	if err != nil || w.unseal("ticket", r.PostFormValue("ticket"), &t) != nil || time.Now().After(t.Until) || !same(t.Cookie, c.Value) {
		return ""
	}
	return t.Key
}

func (w *Web) account(rw http.ResponseWriter, p *Person) {
	w.show(rw, http.StatusOK, view{Title: "Your account", Address: p.Name + "@" + w.Domain, Password: w.Keys.Password(p),
		Mail: w.Mail, Disk: w.Disk, Ticket: w.form(rw, p.key())})
}

func (w *Web) failed(rw http.ResponseWriter, err error, key, subject string) {
	var no No
	var need needCode
	switch {
	case errors.As(err, &need):
		w.show(rw, http.StatusOK, view{Title: "This account exists already", LinkName: need.name + "@" + w.Domain, Subject: subject, Ticket: w.form(rw, key)})
	case errors.As(err, &no):
		w.show(rw, http.StatusForbidden, view{Title: "This did not work", Text: no.Why, Subject: subject})
	default:
		w.Log.Error("cannot do it now", "err", err)
		w.show(rw, http.StatusBadGateway, view{Title: "The chat server does not answer", Text: "Try again in a few minutes.", Start: true})
	}
}

func (w *Web) again(rw http.ResponseWriter) {
	w.show(rw, http.StatusForbidden, view{Title: "Please sign in again", Start: true})
}

func (w *Web) link(rw http.ResponseWriter, r *http.Request) {
	key := w.posted(r)
	if key == "" {
		w.again(rw)
		return
	}
	p, err := w.Desk.Link(context.WithoutCancel(r.Context()), key, r.PostFormValue("code"))
	var need needCode
	if errors.As(err, &need) {
		w.show(rw, http.StatusForbidden, view{Title: "This account exists already", LinkName: need.name + "@" + w.Domain, Wrong: true, Ticket: w.form(rw, key)})
		return
	} else if err != nil {
		w.failed(rw, err, key, "")
		return
	}
	w.account(rw, p)
}

func (w *Web) newPassword(rw http.ResponseWriter, r *http.Request) {
	key := w.posted(r)
	if key == "" {
		w.again(rw)
		return
	}
	p, err := w.Desk.NewPassword(context.WithoutCancel(r.Context()), key)
	if err != nil {
		w.failed(rw, err, key, "")
		return
	}
	w.account(rw, p)
}

// Inner is what the disk and the mail host ask, over a network the world is not on: who came
// with a code (once), whose accounts are shut, and each one's mark, by which
// it sees that a password is another (Keys.Mark), with the time since when; and
// the person (Person.holder), with when their account was made here, and whether it was handed to them.
func (w *Web) Inner() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /redeem", func(rw http.ResponseWriter, r *http.Request) {
		r.Body = http.MaxBytesReader(rw, r.Body, 4<<10)
		code := r.PostFormValue("code")
		w.mu.Lock()
		c, ok := w.codes[code]
		delete(w.codes, code)
		w.mu.Unlock()
		if !ok || time.Now().After(c.until) || !same(c.proof, oauth2.S256ChallengeFromVerifier(r.PostFormValue("word"))) {
			http.Error(rw, "no", http.StatusForbidden)
			return
		}
		json.NewEncoder(rw).Encode(map[string]any{"name": c.name, "mark": c.mark, "since": c.since, "person": c.holder, "made": c.made, "handed": c.handed})
	})
	mux.HandleFunc("GET /people", func(rw http.ResponseWriter, r *http.Request) { // or ?name=NAME: that one alone
		type one struct {
			Shut   bool   `json:"shut"`
			Mark   string `json:"mark"`
			Since  int    `json:"since"`
			Person string `json:"person"`
			Made   int    `json:"made"`
			Handed bool   `json:"handed"`
		}
		all := map[string]one{}
		only, given := r.URL.Query().Get("name"), r.URL.Query().Has("name")
		for _, p := range w.Desk.People.All() {
			if given && p.Name != only {
				continue
			}
			all[p.Name] = one{p.Shut != "", w.Keys.Mark(p), p.Count, p.holder(), p.Made, p.Handed}
		}
		json.NewEncoder(rw).Encode(all)
	})
	return http.HandlerFunc(func(rw http.ResponseWriter, r *http.Request) {
		is := func(token string) bool { return token != "" && same(r.Header.Get("Authorization"), "Bearer "+token) }
		if !is(w.DiskAuth) && !(r.URL.Path == "/people" && is(w.MailAuth)) {
			http.Error(rw, "no", http.StatusUnauthorized)
			return
		}
		mux.ServeHTTP(rw, r)
	})
}

func clip(s string) string { return s[:min(len(s), 100)] }
