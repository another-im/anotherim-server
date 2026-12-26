// Command xmppcheck answers the mail server's question whether a name and a
// password are right, by asking the XMPP server (internal/xmppauth): the
// password of the mailbox is the XMPP password. It is one long-running
// process on the loopback, since the bounds on guessing and the memory of
// good answers live in its memory only; Dovecot asks it through the Lua
// file mailhost/dovecot/xmppcheck.lua. README.md has the settings.
//
//	xmppcheck -domain home.test -server xmpp:5222 -token-file /run/secrets/xmppcheck
//
// One question is one POST to /check, the body being four fields parted by
// tabs: the token, the mail address, the client's address, the password.
// The answer is the status alone: 200 yes, 403 no, 503 cannot tell (400 and
// 401: the question itself is wrong). Logs go to stderr; no password, nor
// a hash of one, is logged, nor a name that is no address of the domain.
package main

import (
	"context"
	"crypto/subtle"
	"crypto/x509"
	"errors"
	"flag"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"dev.another.im/another-im/deltagram/engine/internal/xmppauth"
)

const (
	maxBody  = 4 << 10
	minToken = 16
	// waiting is the time a question may wait for others besides its own
	// check. The Lua file waits longer than both together.
	waiting = 4 * time.Second
)

func main() {
	if err := run(os.Args[1:], os.Stderr); err != nil && !errors.Is(err, flag.ErrHelp) {
		fmt.Fprintln(os.Stderr, "xmppcheck:", err)
		os.Exit(1)
	}
}

type config struct {
	listen string
	token  string
	client xmppauth.Client
	guard  xmppauth.GuardConfig
	people *people // nil: nobody to ask
	policy string  // where Postfix asks about who sends, "" nowhere
	marks  bool    // POST /account too
}

// settings reads the command line and the files it names.
func settings(args []string, stderr io.Writer) (*config, error) {
	fs := flag.NewFlagSet("xmppcheck", flag.ContinueOnError)
	fs.SetOutput(stderr)
	var (
		domain     = fs.String("domain", "", "the mail domain, which is the XMPP domain")
		server     = fs.String("server", "", "host:port of the XMPP server's client port; several with commas, or a name with several addresses, are a cluster's nodes")
		way        = fs.String("tls", "starttls", "starttls, or direct for a port with TLS from the first byte")
		tlsName    = fs.String("tls-name", "", "the name the server's certificate must carry (default: the domain)")
		ca         = fs.String("ca", "", "a PEM file with the CA to trust (default: the system's)")
		listen     = fs.String("listen", "127.0.0.1:8826", "where it is asked: a loopback address, or unix:/absolute/path")
		tokenFile  = fs.String("token-file", "", "the file with the token Dovecot shows")
		perAddress = fs.Int("per-address", 10, "wrong tries of one client address in an hour")
		perAccount = fs.Int("per-account", 20, "wrong tries at one account in an hour")
		cache      = fs.Duration("cache", 5*time.Minute, "how long a good answer is kept in memory, 0 for not at all")
		peopleURL  = fs.String("people", "", "a sign-on service's address that says who was shut out or has a new password (the token in SSO_PEOPLE_TOKEN); needs -end-fd")
		policy     = fs.String("policy", "", "with -people: a loopback address where Postfix asks whether somebody who sends was shut out")
		marks      = fs.Bool("marks", false, "answer POST /account too, a check that says the account's mark; needs -cache 0")
		endFD      = fs.Int("end-fd", 0, "the file descriptor the addresses are written to whose open connections are to end")
		timeout    = fs.Duration("timeout", xmppauth.DefaultTimeout, "the longest check at the XMPP server")
	)
	if err := fs.Parse(args); err != nil {
		return nil, err
	}
	if fs.NArg() > 0 {
		return nil, fmt.Errorf("unexpected %q", fs.Arg(0))
	}
	d := strings.ToLower(*domain)
	if err := xmppauth.ValidDomain(d); err != nil {
		return nil, fmt.Errorf("-domain: %w", err)
	}
	for _, s := range strings.Split(*server, ",") {
		if host, port, err := net.SplitHostPort(s); err != nil || host == "" || port == "" {
			return nil, fmt.Errorf("-server: %q is not host:port", s)
		}
	}
	if *way != "starttls" && *way != "direct" {
		return nil, fmt.Errorf("-tls: %q is neither starttls nor direct", *way)
	}
	if path, ok := strings.CutPrefix(*listen, "unix:"); ok {
		if !filepath.IsAbs(path) {
			return nil, fmt.Errorf("-listen: %q is not unix: and an absolute path", *listen)
		}
	} else if at, err := netip.ParseAddrPort(*listen); err != nil || !at.Addr().IsLoopback() {
		return nil, fmt.Errorf("-listen: %q is not a loopback address and port: passwords pass there in the clear", *listen)
	}
	if *perAddress < 1 || *perAccount < 1 {
		return nil, errors.New("-per-address and -per-account: at least 1")
	}
	if *cache < 0 || *timeout <= 0 {
		return nil, errors.New("-cache and -timeout: not below nought, and some time for -timeout")
	}
	if *marks && *cache != 0 {
		return nil, errors.New("-marks needs -cache 0: an answer from memory has no mark")
	}
	c := &config{
		listen: *listen,
		marks:  *marks,
		client: xmppauth.Client{
			Address:   *server,
			Domain:    d,
			TLSName:   *tlsName,
			DirectTLS: *way == "direct",
			Timeout:   *timeout,
		},
		guard: xmppauth.GuardConfig{
			Domain:     d,
			PerAddress: *perAddress,
			PerAccount: *perAccount,
			Cache:      *cache,
		},
	}
	if *ca != "" {
		pem, err := os.ReadFile(*ca)
		if err != nil {
			return nil, fmt.Errorf("-ca: %w", err)
		}
		c.client.Roots = x509.NewCertPool()
		if !c.client.Roots.AppendCertsFromPEM(pem) {
			return nil, fmt.Errorf("-ca: no certificate in %s", *ca)
		}
	}
	if *peopleURL != "" {
		p, err := newPeople(*peopleURL, os.Getenv(peopleToken), d)
		if err != nil {
			return nil, err
		}
		if *endFD < 3 {
			return nil, errors.New("-people needs -end-fd, 3 or more")
		}
		if p.end, err = endOn(*endFD); err != nil {
			return nil, err
		}
		if at, err := netip.ParseAddrPort(*policy); *policy != "" && (err != nil || !at.Addr().IsLoopback()) {
			return nil, fmt.Errorf("-policy: %q is not a loopback address and port", *policy)
		}
		c.people, c.policy = p, *policy
	}
	os.Unsetenv(peopleToken)
	var err error
	if c.token, err = readToken(*tokenFile); err != nil {
		return nil, fmt.Errorf("-token-file: %w", err)
	}
	return c, nil
}

// listenAt opens the place it is asked at. A socket is its owner's alone from
// the first moment, so who asks has the same uid; one that a killed process
// left behind is taken away.
func listenAt(at string) (net.Listener, error) {
	path, ok := strings.CutPrefix(at, "unix:")
	if !ok {
		return net.Listen("tcp", at)
	}
	if st, err := os.Lstat(path); err == nil && st.Mode().Type() == os.ModeSocket {
		if err := os.Remove(path); err != nil {
			return nil, err
		}
	}
	defer syscall.Umask(syscall.Umask(0o177))
	return net.Listen("unix", path)
}

// readToken reads the token both sides know. Without one, any program on
// the host could try passwords here under client addresses it makes up.
func readToken(path string) (string, error) {
	st, err := os.Stat(path)
	if err != nil {
		return "", err
	}
	if st.Mode().Perm()&0o007 != 0 {
		return "", fmt.Errorf("%s is open to every user", path)
	}
	b, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	token := strings.TrimSpace(string(b))
	if len(token) < minToken || strings.ContainsAny(token, " \t\r\n") {
		return "", fmt.Errorf("%s must hold one word of at least %d characters", path, minToken)
	}
	return token, nil
}

// newHandler answers the questions; within is the longest one may take. With
// marks, POST /account is a check whose yes comes with the account's mark, as
// "mark ID", or "mark " where there is none; with ?make one is made then.
func newHandler(g *xmppauth.Guard, token string, within time.Duration, marks bool, log *slog.Logger) http.Handler {
	mux := http.NewServeMux()
	check := func(w http.ResponseWriter, r *http.Request, mark *xmppauth.Mark) {
		body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBody))
		fields := strings.SplitN(string(body), "\t", 4)
		if err != nil || len(fields) != 4 {
			log.Warn("a question that cannot be read")
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		if subtle.ConstantTimeCompare([]byte(fields[0]), []byte(token)) != 1 {
			log.Warn("a question with a wrong token: is the token file the same on both sides?")
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		// An address that cannot be read stays the zero one, which the
		// guard refuses.
		client, _ := netip.ParseAddr(fields[2])
		ctx, cancel := context.WithTimeout(r.Context(), within)
		defer cancel()
		if mark != nil {
			ctx = xmppauth.WithMark(ctx, mark)
		}
		answer, err := g.Check(ctx, fields[1], fields[3], client)
		if answer == xmppauth.Yes && mark != nil && !mark.Read {
			answer, err = xmppauth.CannotTell, xmppauth.ErrMark
		}
		// A name that is no address of ours may be a password typed into
		// the wrong field.
		account := strings.ToLower(fields[1])
		if errors.Is(err, xmppauth.ErrName) {
			account = "(not an address of the domain)"
		}
		switch answer {
		case xmppauth.Yes:
			log.Info("signed in", "account", account, "client", client)
			w.WriteHeader(http.StatusOK)
			if mark != nil {
				io.WriteString(w, "mark "+mark.ID)
			}
		case xmppauth.No:
			log.Info("refused", "account", account, "client", client, "why", err)
			w.WriteHeader(http.StatusForbidden)
		default:
			log.Warn("cannot tell", "account", account, "client", client, "why", err)
			w.WriteHeader(http.StatusServiceUnavailable)
		}
	}
	mux.HandleFunc("POST /check", func(w http.ResponseWriter, r *http.Request) { check(w, r, nil) })
	if marks {
		mux.HandleFunc("POST /account", func(w http.ResponseWriter, r *http.Request) {
			check(w, r, &xmppauth.Mark{Make: r.URL.Query().Has("make")})
		})
	}
	return mux
}

func run(args []string, stderr io.Writer) error {
	c, err := settings(args, stderr)
	if err != nil {
		return err
	}
	log := slog.New(slog.NewTextHandler(stderr, nil))
	harden(log)
	within := c.client.Timeout + waiting
	guard := xmppauth.NewGuard(c.guard, c.client.Check)
	srv := &http.Server{
		Handler:           newHandler(guard, c.token, within, c.marks, log),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       5 * time.Second,
		WriteTimeout:      within + 5*time.Second,
		IdleTimeout:       time.Minute,
		MaxHeaderBytes:    maxBody,
		ErrorLog:          slog.NewLogLogger(log.Handler(), slog.LevelWarn),
	}
	ln, err := listenAt(c.listen)
	if err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer stop()
	if c.people != nil {
		c.people.forget, c.people.log = guard.Forget, log
		if c.policy != "" {
			ln, err := net.Listen("tcp", c.policy)
			if err != nil {
				return err
			}
			defer ln.Close()
			go c.people.policy(ln)
		}
		go c.people.run(ctx)
	}
	served := make(chan error, 1)
	go func() { served <- srv.Serve(ln) }()
	log.Info("ready", "listen", c.listen, "server", c.client.Address, "domain", c.client.Domain)
	select {
	case err := <-served:
		return err
	case <-ctx.Done():
	}
	ctx, cancel := context.WithTimeout(context.Background(), within)
	defer cancel()
	return srv.Shutdown(ctx)
}
