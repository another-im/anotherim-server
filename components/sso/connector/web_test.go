// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"crypto/rand"
	"crypto/rsa"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"regexp"
	"strings"
	"testing"
	"time"

	"golang.org/x/oauth2"
)

// browser keeps the one cookie.
type browser struct {
	r      *rig
	cookie string
}

func (b *browser) do(method, path string, form url.Values) *http.Response {
	req := httptest.NewRequest(method, "https://sso.test"+path, strings.NewReader(form.Encode()))
	if form != nil {
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	}
	if b.cookie != "" {
		req.AddCookie(&http.Cookie{Name: cookie, Value: b.cookie})
	}
	rec := httptest.NewRecorder()
	b.r.web.Handler().ServeHTTP(rec, req)
	res := rec.Result()
	for _, c := range res.Cookies() {
		if c.Name == cookie {
			b.cookie = c.Value
		}
	}
	return res
}

func text(res *http.Response) string {
	var b strings.Builder
	buf := make([]byte, 64<<10)
	for {
		n, err := res.Body.Read(buf)
		b.Write(buf[:n])
		if err != nil {
			return b.String()
		}
	}
}

// toProvider follows /start and plays the provider's sign-in page: the
// address the browser comes back with.
func (b *browser) toProvider(path string) string {
	b.r.Helper()
	res := b.do("GET", path, nil)
	to, err := res.Location()
	if err != nil {
		b.r.Fatal(res.StatusCode, text(res))
	}
	q := to.Query()
	b.r.must("PKCE, state and nonce", q.Get("code_challenge_method") == "S256" && len(q.Get("state")) >= 32 && len(q.Get("nonce")) >= 32)
	b.r.must("offline access asked for", strings.Contains(q.Get("scope"), "offline_access"))
	code := randomText(8)
	b.r.stand.mu.Lock()
	b.r.stand.codes[code] = q
	b.r.stand.mu.Unlock()
	return "/back?" + url.Values{"code": {code}, "state": {q.Get("state")}}.Encode()
}

func (b *browser) signIn() (int, string) {
	res := b.do("GET", b.toProvider("/start"), nil)
	return res.StatusCode, text(res)
}

var (
	passwordRE = regexp.MustCompile(`[a-z2-7]{6}-[a-z2-7]{6}-[a-z2-7]{6}-[a-z2-7]{6}`)
	ticketRE   = regexp.MustCompile(`name="ticket" value="([^"]+)"`)
)

func TestFirstAndSecondVisit(t *testing.T) {
	r := newRig(t)
	code, page := (&browser{r: r}).signIn()
	pw := passwordRE.FindString(page)
	r.must("the account and its password", code == 200 && strings.Contains(page, "ann@test") && pw != "" && r.acc.password["ann"] == pw)
	// renamed at the provider: the same person, account and password
	r.stand.person["preferred_username"] = "bea"
	_, page = (&browser{r: r}).signIn()
	r.must("the same again", strings.Contains(page, "ann@test") && passwordRE.FindString(page) == pw && len(r.acc.password) == 1)
	r.start(testKey, "")
	_, page = (&browser{r: r}).signIn()
	r.must("the same after a restart", passwordRE.FindString(page) == pw)
}

func TestNewPassword(t *testing.T) {
	r := newRig(t)
	b := &browser{r: r}
	_, page := b.signIn()
	pw := r.acc.password["ann"]
	form := url.Values{"ticket": {ticketRE.FindStringSubmatch(page)[1]}}
	other := &browser{r: r, cookie: randomText(16)}
	r.must("not with another browser's cookie", other.do("POST", "/new-password", form).StatusCode == 403 && r.acc.password["ann"] == pw)
	r.must("not without a ticket", b.do("POST", "/new-password", url.Values{}).StatusCode == 403 && r.acc.password["ann"] == pw)
	page = text(b.do("POST", "/new-password", form))
	r.must("a new one", r.acc.password["ann"] != pw && passwordRE.FindString(page) == r.acc.password["ann"])
	req := httptest.NewRequest("POST", "https://sso.test/new-password", strings.NewReader(form.Encode()))
	req.Header.Set("Sec-Fetch-Site", "cross-site")
	rec := httptest.NewRecorder()
	r.web.Handler().ServeHTTP(rec, req)
	r.must("nothing from another site", rec.Code == 403)
}

func TestReplay(t *testing.T) {
	r := newRig(t)
	b := &browser{r: r}
	back := b.toProvider("/start")
	was := b.cookie
	r.must("the first time", b.do("GET", back, nil).StatusCode == 200)
	r.must("the state is gone with the cookie", b.do("GET", back, nil).StatusCode == 400)
	r.must("the code is not good twice", (&browser{r: r, cookie: was}).do("GET", back, nil).StatusCode == 403)
	r.must("another browser's sign-in", (&browser{r: r}).do("GET", b.toProvider("/start"), nil).StatusCode == 400)
	c := &browser{r: r}
	c.toProvider("/start")
	r.must("another state", c.do("GET", "/back?code=x&state=y", nil).StatusCode == 400)
	c.toProvider("/start")
	r.must("nobody signed in", (&browser{r: r, cookie: "x"}).do("GET", "/back?error=access_denied", nil).StatusCode == 400)
}

func TestBadTokens(t *testing.T) {
	other, _ := rsa.GenerateKey(rand.Reader, 2048)
	for name, bad := range map[string]func(s *stand){
		"another client's": func(s *stand) { s.change = func(c map[string]any) { c["aud"] = "shop" } },
		"made for another": func(s *stand) { s.change = func(c map[string]any) { c["azp"] = "shop" } },
		"two audiences":    func(s *stand) { s.change = func(c map[string]any) { c["aud"] = []string{"chat", "shop"} } },
		"another issuer":   func(s *stand) { s.change = func(c map[string]any) { c["iss"] = "https://other.test" } },
		"expired":          func(s *stand) { s.change = func(c map[string]any) { c["exp"] = time.Now().Add(-time.Hour).Unix() } },
		"another nonce":    func(s *stand) { s.change = func(c map[string]any) { c["nonce"] = "x" } },
		"no nonce":         func(s *stand) { s.change = func(c map[string]any) { delete(c, "nonce") } },
		"another key":      func(s *stand) { s.sign = other },
	} {
		t.Run(name, func(t *testing.T) {
			r := newRig(t)
			bad(r.stand)
			code, _ := (&browser{r: r}).signIn()
			r.must("refused, and no account", code == 403 && len(r.acc.password) == 0 && len(r.desk.People.All()) == 0)
		})
	}
}

func TestProviderAway(t *testing.T) {
	r := newRig(t)
	url := r.stand.URL
	r.stand.Close()
	res := (&browser{r: r}).do("GET", "/start", nil)
	r.must("said so, without its address", res.StatusCode == 502 && !strings.Contains(text(res), url))
}

func TestHeaders(t *testing.T) {
	r := newRig(t)
	b := &browser{r: r}
	res := b.do("GET", "/start", nil)
	c := res.Header.Get("Set-Cookie")
	r.must("the cookie", strings.HasPrefix(c, "__Host-sso=") && strings.Contains(c, "Secure") && strings.Contains(c, "HttpOnly") && strings.Contains(c, "SameSite=Lax"))
	res = b.do("GET", "/", nil)
	csp := res.Header.Get("Content-Security-Policy")
	r.must("the policy", strings.Contains(csp, "default-src 'none'") && !strings.Contains(csp, "script-src") && res.Header.Get("Cache-Control") == "no-store")
	r.must("nothing from elsewhere in the page", !regexp.MustCompile(`(src|href)="(https?:)?//`).MatchString(pageText) && !strings.Contains(pageText, "url("))
}

func TestDisk(t *testing.T) {
	r := newRig(t)
	word := oauth2.GenerateVerifier()
	path := "/disk?" + url.Values{"state": {strings.Repeat("s", 40)}, "proof": {oauth2.S256ChallengeFromVerifier(word)}}.Encode()
	redeem := func(auth, code, word string) (int, string) {
		req := httptest.NewRequest("POST", "http://sso:8081/redeem", strings.NewReader(url.Values{"code": {code}, "word": {word}}.Encode()))
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		req.Header.Set("Authorization", auth)
		rec := httptest.NewRecorder()
		r.web.Inner().ServeHTTP(rec, req)
		var a struct {
			Name, Person string
			Made         int
		}
		json.Unmarshal(rec.Body.Bytes(), &a)
		if p := r.desk.People.ByName(a.Name); p != nil {
			r.must("and which person, as /people says it", a.Person == p.holder() && a.Made == p.Made && a.Made > 0)
		}
		return rec.Code, a.Name
	}
	come := func() string {
		b := &browser{r: r}
		to, err := b.do("GET", b.toProvider(path), nil).Location()
		if err != nil {
			t.Fatal(err)
		}
		r.must("to the disk alone, with its state", strings.HasPrefix(to.String(), "https://cloud.test/index.php/apps/anotherim/sso/back?") && to.Query().Get("state") == strings.Repeat("s", 40))
		return to.Query().Get("code")
	}
	code := come()
	c, _ := redeem("Bearer wrong", code, word)
	r.must("not without the token", c == 401)
	c, name := redeem("Bearer tok", code, word)
	r.must("who it is", c == 200 && name == "ann")
	c, _ = redeem("Bearer tok", code, word)
	r.must("once", c == 403)
	code = come()
	c, _ = redeem("Bearer tok", code, "another")
	r.must("not without the word of the browser's session", c == 403)
	c, _ = redeem("Bearer tok", code, word)
	r.must("and then not at all", c == 403)
	r.must("a bad state is no way in", (&browser{r: r}).do("GET", "/disk?state=<x>&proof=y", nil).StatusCode == 400)
}

// The mail host asks about the people, and has no other door.
func TestMailAsks(t *testing.T) {
	r := newRig(t)
	r.people("ann")
	ask := func(method, path, token string) int {
		req := httptest.NewRequest(method, "http://sso:8081"+path, nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		r.web.Inner().ServeHTTP(rec, req)
		return rec.Code
	}
	r.must("the people", ask("GET", "/people", "mail-tok") == 200 && ask("GET", "/people", "tok") == 200)
	r.must("not the disk's codes", ask("POST", "/redeem", "mail-tok") == 401 && ask("POST", "/redeem", "tok") == 403)
	r.must("nor with another token, or none", ask("GET", "/people", "x") == 401 && ask("GET", "/people", "") == 401)
	r.web.MailAuth = ""
	r.must("nor with an empty one, where there is no mail", ask("GET", "/people", "") == 401)
}
