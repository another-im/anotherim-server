package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"dev.another.im/another-im/deltagram/engine/internal/xmppauth"
)

const testToken = "0123456789abcdef0123"

func newTestHandler(t *testing.T) (http.Handler, *bytes.Buffer) {
	t.Helper()
	var logged bytes.Buffer
	g := xmppauth.NewGuard(xmppauth.GuardConfig{Domain: "home.test"},
		func(_ context.Context, name, password string) (xmppauth.Answer, error) {
			switch password {
			case "right one":
				return xmppauth.Yes, nil
			case "server down":
				return xmppauth.CannotTell, errors.New("no route")
			}
			return xmppauth.No, xmppauth.ErrWrong
		})
	return newHandler(g, testToken, time.Second, false, slog.New(slog.NewTextHandler(&logged, nil))), &logged
}

func TestHandler(t *testing.T) {
	for _, c := range []struct {
		name, body string
		want       int
	}{
		{"right", testToken + "\tann@home.test\t192.0.2.1\tright one", http.StatusOK},
		{"wrong", testToken + "\tann@home.test\t192.0.2.1\tSECRET", http.StatusForbidden},
		{"tab in a password", testToken + "\tann@home.test\t192.0.2.1\tright one\tSECRET", http.StatusForbidden},
		{"another domain", testToken + "\tann@example.org\t192.0.2.1\tright one", http.StatusForbidden},
		{"password typed as the name", testToken + "\tSECRET\t192.0.2.1\tx", http.StatusForbidden},
		{"server down", testToken + "\tann@home.test\t192.0.2.1\tserver down", http.StatusServiceUnavailable},
		{"no client address", testToken + "\tann@home.test\t\tright one", http.StatusServiceUnavailable},
		{"wrong token", "0123456789abcdef0124\tann@home.test\t192.0.2.1\tright one", http.StatusUnauthorized},
		{"no token", "\tann@home.test\t192.0.2.1\tright one", http.StatusUnauthorized},
		{"too few fields", testToken + "\tann@home.test\tSECRET", http.StatusBadRequest},
		{"empty", "", http.StatusBadRequest},
		{"too long", testToken + "\tann@home.test\t192.0.2.1\t" + strings.Repeat("SECRET", 2000), http.StatusBadRequest},
	} {
		h, logged := newTestHandler(t)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("POST", "/check", strings.NewReader(c.body)))
		if w.Code != c.want {
			t.Errorf("%s: %d, want %d", c.name, w.Code, c.want)
		}
		if w.Body.Len() != 0 {
			t.Errorf("%s: answered %q", c.name, w.Body)
		}
		for _, secret := range []string{"SECRET", "right one", testToken} {
			if strings.Contains(logged.String(), secret) {
				t.Errorf("%s: logged %s", c.name, logged)
			}
		}
	}
}

func TestHandlerTakesNothingElse(t *testing.T) {
	h, _ := newTestHandler(t)
	for _, r := range []*http.Request{
		httptest.NewRequest("GET", "/check", nil),
		httptest.NewRequest("POST", "/", strings.NewReader(testToken+"\tann@home.test\t192.0.2.1\tright one")),
	} {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code == http.StatusOK {
			t.Errorf("%s %s: %d", r.Method, r.URL, w.Code)
		}
	}
}

func TestReadToken(t *testing.T) {
	dir := t.TempDir()
	write := func(name, text string, mode os.FileMode) string {
		p := filepath.Join(dir, name)
		if err := os.WriteFile(p, []byte(text), mode); err != nil {
			t.Fatal(err)
		}
		return p
	}
	if got, err := readToken(write("good", testToken+"\n", 0o640)); err != nil || got != testToken {
		t.Errorf("%q, %v", got, err)
	}
	for name, p := range map[string]string{
		"readable by all": write("open", testToken, 0o644),
		"short":           write("short", "abc", 0o600),
		"two words":       write("words", testToken+"\t"+testToken, 0o600),
		"missing":         filepath.Join(dir, "none"),
	} {
		if _, err := readToken(p); err == nil {
			t.Errorf("%s: taken", name)
		}
	}
}

func TestListenAtSocket(t *testing.T) {
	path := filepath.Join(t.TempDir(), "socket")
	token := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(token, []byte(testToken), 0o600); err != nil {
		t.Fatal(err)
	}
	s, err := settings([]string{"-domain", "home.test", "-server", "xmpp:5222", "-listen", "unix:" + path, "-token-file", token}, io.Discard)
	if err != nil || s.listen != "unix:"+path {
		t.Fatal(err)
	}
	// one that a killed process left: nobody listens, the name is taken
	dead, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	dead.SetUnlinkOnClose(false)
	dead.Close()
	ln, err := listenAt(s.listen)
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	if st, err := os.Stat(path); err != nil || st.Mode().Perm() != 0o600 {
		t.Errorf("%v, %v", st, err)
	}
	if c, err := net.Dial("unix", path); err != nil {
		t.Error(err)
	} else {
		c.Close()
	}
	if _, err := listenAt("unix:" + token); err == nil {
		t.Error("a file that is no socket was replaced")
	}
}

func TestSettings(t *testing.T) {
	dir := t.TempDir()
	token := filepath.Join(dir, "token")
	if err := os.WriteFile(token, []byte(testToken), 0o600); err != nil {
		t.Fatal(err)
	}
	notPEM := filepath.Join(dir, "ca.pem")
	if err := os.WriteFile(notPEM, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	good := []string{"-domain", "home.test", "-server", "xmpp:5222", "-token-file", token}
	s, err := settings(good, io.Discard)
	if err != nil {
		t.Fatal(err)
	}
	if s.listen != "127.0.0.1:8826" || s.client.DirectTLS || s.client.Roots != nil ||
		s.guard.PerAddress != 10 || s.guard.PerAccount != 20 || s.guard.Cache != 5*time.Minute {
		t.Errorf("defaults: %+v", s)
	}
	for name, more := range map[string][]string{
		"open to the network": {"-listen", "0.0.0.0:8826"},
		"every address":       {"-listen", ":8826"},
		"a name":              {"-listen", "mailhost:8826"},
		"a relative socket":   {"-listen", "unix:socket"},
		"unknown TLS way":     {"-tls", "none"},
		"no server":           {"-server", ""},
		"server without port": {"-server", "xmpp"},
		"bad domain":          {"-domain", "a b"},
		"no token":            {"-token-file", ""},
		"CA file missing":     {"-ca", filepath.Join(dir, "none")},
		"CA file not PEM":     {"-ca", notPEM},
		"bound of nought":     {"-per-address", "0"},
		"negative cache":      {"-cache", "-1m"},
		"no time":             {"-timeout", "0s"},
		"a stray word":        {"word"},
	} {
		if _, err := settings(append(good[:len(good):len(good)], more...), io.Discard); err == nil {
			t.Errorf("%s: taken", name)
		}
	}
}

// A yes that came without a look at the mark is no yes at /account, which is
// not there at all without -marks.
func TestHandlerMarks(t *testing.T) {
	g := xmppauth.NewGuard(xmppauth.GuardConfig{Domain: "home.test"},
		func(_ context.Context, name, password string) (xmppauth.Answer, error) { return xmppauth.Yes, nil })
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	for marks, want := range map[bool]int{false: http.StatusNotFound, true: http.StatusServiceUnavailable} {
		w := httptest.NewRecorder()
		newHandler(g, testToken, time.Second, marks, log).ServeHTTP(w,
			httptest.NewRequest("POST", "/account?make", strings.NewReader(testToken+"\tann@home.test\t192.0.2.1\tx")))
		if w.Code != want || strings.Contains(w.Body.String(), "mark") {
			t.Errorf("marks %v: %d %q, want %d", marks, w.Code, w.Body, want)
		}
	}
}
