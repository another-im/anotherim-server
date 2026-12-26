package main

import (
	"bufio"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"
)

const peopleTestToken = "0123456789abcdef"

func TestPeople(t *testing.T) {
	status, body, auth := 200, "", ""
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		auth = r.Header.Get("Authorization")
		if status == 302 {
			w.Header().Set("Location", "/elsewhere")
		}
		w.WriteHeader(status)
		io.WriteString(w, body)
	}))
	defer srv.Close()
	p, err := newPeople(srv.URL+"/people", peopleTestToken, "home.test")
	if err != nil {
		t.Fatal(err)
	}
	p.log = slog.New(slog.DiscardHandler)
	old, later := p.started.Unix()-100, p.started.Unix()+100
	var forgot, ended []string
	var broken error
	p.forget = func(n string) { forgot = append(forgot, n) }
	p.end = func(a string) error {
		if broken == nil {
			ended = append(ended, a)
		}
		return broken
	}
	one := func(name, mark string, shut bool, since int64) string {
		return fmt.Sprintf(`%q:{"shut":%v,"mark":%q,"since":%d}`, name, shut, mark, since)
	}
	round := func(what string, code int, answer string, want ...string) {
		t.Helper()
		status, body, forgot, ended = code, answer, nil, nil
		p.round(t.Context())
		slices.Sort(ended)
		if !slices.Equal(ended, want) {
			t.Errorf("%s: ended %v, want %v", what, ended, want)
		}
		if broken == nil && len(forgot) != len(want) {
			t.Errorf("%s: forgot %v", what, forgot)
		}
	}
	list := func(s ...string) string { return "{" + strings.Join(s, ",") + "}" }
	ann, bob := one("ann", "a1", false, old), one("bob", "b1", false, old)
	round("first sight", 200, list(ann, bob))
	if auth != "Bearer "+peopleTestToken {
		t.Error(auth)
	}
	round("the same again", 200, list(ann, bob))
	round("a new password", 200, list(one("ann", "a2", false, later), bob), "ann@home.test")
	round("no more of it", 200, list(one("ann", "a2", false, later), bob))
	shut := one("bob", "b1", true, old)
	round("shut out", 200, list(shut), "bob@home.test")
	round("  at each answer", 200, list(shut), "bob@home.test")
	round("  also when the list lacks him: that is no way back in", 200, list(one("ann", "a2", false, later)), "bob@home.test")
	round("  and when it is empty", 200, list(), "bob@home.test")
	for who, want := range map[string]bool{"bob@home.test": true, "BOB@home.test": true, "ann@home.test": false, "bob@elsewhere.test": false, "": false} {
		if p.isShut(who) != want {
			t.Errorf("%s is shut: %v", who, !want)
		}
	}
	round("  a failure changes nothing", 500, "")
	if !p.isShut("bob@home.test") {
		t.Error("open again by a failure")
	}
	round("let in again, another password", 200, list(one("bob", "b2", false, later)), "bob@home.test")
	if p.isShut("bob@home.test") {
		t.Error("let in again, and still shut")
	}
	round("gone from the list means nothing", 200, list())
	round("first sight, with a password newer than this process", 200, list(one("eve", "e1", false, later)), "eve@home.test")
	// what is no answer changes nothing, and nothing is forgotten by it
	for _, c := range []struct {
		code int
		body string
	}{{401, ""}, {500, ""}, {302, ""}, {200, ""}, {200, "null"}, {200, "[]"}, {200, `{"eve":`}, {200, "<html>"}} {
		round(fmt.Sprint("no answer: ", c), c.code, c.body)
	}
	round("and then the next change is seen", 200, list(one("eve", "e2", false, later)), "eve@home.test")
	round("an entry without its fields, a name that is none", 200, `{"eve":{"mark":"e3"},"x\ny":{"shut":true,"mark":"m"},"":{"shut":true,"mark":"m"}}`)
	broken = io.ErrClosedPipe
	round("nobody there to end them", 200, list(one("ida", "i1", true, old)))
	broken = nil
	round("  told again", 200, list(one("ida", "i1", true, old)), "ida@home.test")

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go p.policy(ln)
	c, err := net.Dial("tcp", ln.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(5 * time.Second))
	in := bufio.NewReader(c)
	const closed = "action=421 4.7.0 this account is closed"
	for _, q := range [][2]string{{"ida@home.test", closed}, {"ann@home.test", "action=DUNNO"}, {"", "action=DUNNO"}, {"ida@home.test", closed}} {
		fmt.Fprintf(c, "request=smtpd_access_policy\nprotocol_state=MAIL\nsasl_username=%s\n\n", q[0])
		got, _ := in.ReadString('\n')
		if end, err := in.ReadString('\n'); strings.TrimSpace(got) != q[1] || end != "\n" || err != nil {
			t.Errorf("%s: %q, %v", q[0], got, err)
		}
	}

	for at, token := range map[string]string{"sso:8081/people": peopleTestToken, "ftp://sso/": peopleTestToken, "http:///x": peopleTestToken, "http://sso/": "short"} {
		if _, err := newPeople(at, token, "home.test"); err == nil {
			t.Error(at, token)
		}
	}
	if peopleEvery != time.Minute {
		t.Error("the docs say a minute")
	}
}
