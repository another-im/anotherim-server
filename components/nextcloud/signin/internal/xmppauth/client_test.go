package xmppauth

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/hmac"
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/xml"
	"errors"
	"fmt"
	"hash"
	"io"
	"math/big"
	"net"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const (
	testUser = "ann"
	testPass = "right, a=b пароль"
)

// selfSigned is a certificate for name and the pool that trusts it.
func selfSigned(t *testing.T, name string) (tls.Certificate, *x509.CertPool) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: name},
		DNSNames:              []string{name},
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(time.Hour),
		IsCA:                  true,
		BasicConstraintsValid: true,
		KeyUsage:              x509.KeyUsageDigitalSignature | x509.KeyUsageCertSign,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	leaf, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	pool := x509.NewCertPool()
	pool.AddCert(leaf)
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, pool
}

// fakeServer stands in for the XMPP server: one connection, TLS, the
// stream's opening and SASL, with its faults to be switched on.
type fakeServer struct {
	cert     tls.Certificate
	startTLS bool
	mechs    []string

	noStartTLS   bool   // startTLS, but it is not offered
	afterProceed string // sent in the clear behind <proceed/>
	features     string // instead of the mechanisms
	lie          bool   // a wrong signature in the last SCRAM message
	noProof      bool   // <success/> without the last SCRAM message
	inChallenge  bool   // the last SCRAM message in a challenge of its own
	early        string // instead of any answer to <auth/>

	session func(c net.Conn, d *xml.Decoder) // after a success, in place of reading on

	// What it saw; read them after wait.
	done  chan struct{}
	to    string
	mech  string
	after []string // elements after the SASL answer
}

type stanza struct {
	XMLName xml.Name
	Mech    string `xml:"mechanism,attr"`
	Text    string `xml:",chardata"`
}

func b64(s string) string { return base64.StdEncoding.EncodeToString([]byte(s)) }

func unb64(s string) string {
	b, _ := base64.StdEncoding.DecodeString(s)
	return string(b)
}

const nsAttr = " xmlns='urn:ietf:params:xml:ns:xmpp-sasl'"

const notAuthorized = "<failure" + nsAttr + "><not-authorized/></failure>"

// open reads the client's stream header and answers with features.
func (f *fakeServer) open(c net.Conn, features string) *xml.Decoder {
	d := xml.NewDecoder(c)
	for {
		tok, err := d.Token()
		if err != nil {
			return nil
		}
		if el, ok := tok.(xml.StartElement); ok {
			for _, a := range el.Attr {
				if a.Name.Local == "to" {
					f.to = a.Value
				}
			}
			break
		}
	}
	io.WriteString(c, "<?xml version='1.0'?><stream:stream xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams' id='1' from='home.test' version='1.0'>"+
		"<stream:features>"+features+"</stream:features>")
	return d
}

func next(d *xml.Decoder) *stanza {
	for {
		tok, err := d.Token()
		if err != nil {
			return nil
		}
		if el, ok := tok.(xml.StartElement); ok {
			var s stanza
			if d.DecodeElement(&s, &el) != nil {
				return nil
			}
			return &s
		}
	}
}

func (f *fakeServer) serve(raw net.Conn) {
	defer close(f.done)
	defer raw.Close()
	if f.startTLS {
		offer := "<starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'><required/></starttls>"
		if f.noStartTLS {
			offer = "<mechanisms" + nsAttr + "><mechanism>PLAIN</mechanism></mechanisms>"
		}
		d := f.open(raw, offer)
		if d == nil {
			return
		}
		s := next(d)
		if s == nil || s.XMLName.Local != "starttls" {
			if s != nil {
				f.mech = s.Mech
			}
			return
		}
		io.WriteString(raw, "<proceed xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>"+f.afterProceed)
	}
	// Without tickets: net.Pipe has no buffer, and nobody reads them there.
	c := tls.Server(raw, &tls.Config{Certificates: []tls.Certificate{f.cert}, SessionTicketsDisabled: true})
	if c.Handshake() != nil {
		return
	}
	features := f.features
	if features == "" {
		features = "<mechanisms" + nsAttr + ">"
		for _, m := range f.mechs {
			features += "<mechanism>" + m + "</mechanism>"
		}
		features += "</mechanisms>"
	}
	d := f.open(c, features)
	if d == nil {
		return
	}
	s := next(d)
	if s == nil {
		return
	}
	f.mech = s.Mech
	switch {
	case f.early != "":
		io.WriteString(c, f.early)
	case s.Mech == "PLAIN":
		if unb64(s.Text) == "\x00"+testUser+"\x00"+testPass {
			io.WriteString(c, "<success"+nsAttr+"/>")
		} else {
			io.WriteString(c, notAuthorized)
		}
	case s.Mech == "SCRAM-SHA-1":
		f.scram(c, d, sha1.New, unb64(s.Text))
	case s.Mech == "SCRAM-SHA-256":
		f.scram(c, d, sha256.New, unb64(s.Text))
	}
	if f.session != nil {
		if d := f.open(c, "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"); d != nil {
			f.session(c, d)
		}
		return
	}
	for s := next(d); s != nil; s = next(d) {
		f.after = append(f.after, s.XMLName.Local)
	}
}

func (f *fakeServer) scram(c net.Conn, d *xml.Decoder, h func() hash.Hash, first string) {
	mac := func(key []byte, s string) []byte {
		m := hmac.New(h, key)
		io.WriteString(m, s)
		return m.Sum(nil)
	}
	bare, ok := strings.CutPrefix(first, "n,,")
	_, nonce, _ := strings.Cut(bare, ",r=")
	if !ok || nonce == "" {
		io.WriteString(c, "<failure"+nsAttr+"><malformed-request/></failure>")
		return
	}
	salt := "0123456789abcdef"
	serverFirst := "r=" + nonce + "SRV,s=" + b64(salt) + ",i=4096"
	io.WriteString(c, "<challenge"+nsAttr+">"+b64(serverFirst)+"</challenge>")
	s := next(d)
	if s == nil {
		return
	}
	noProof, proof, _ := strings.Cut(unb64(s.Text), ",p=")
	salted, err := pbkdf2.Key(h, testPass, []byte(salt), 4096, h().Size())
	if err != nil {
		return
	}
	auth := bare + "," + serverFirst + "," + noProof
	clientKey := mac(salted, "Client Key")
	stored := h()
	stored.Write(clientKey)
	want := make([]byte, len(clientKey))
	subtle.XORBytes(want, clientKey, mac(stored.Sum(nil), auth))
	if !strings.HasPrefix(bare, "n="+testUser+",") || proof != b64(string(want)) {
		io.WriteString(c, notAuthorized)
		return
	}
	sig := mac(mac(salted, "Server Key"), auth)
	if f.lie {
		sig[0] ^= 1
	}
	last := b64("v=" + b64(string(sig)))
	switch {
	case f.noProof:
		io.WriteString(c, "<success"+nsAttr+"/>")
	case f.inChallenge:
		io.WriteString(c, "<challenge"+nsAttr+">"+last+"</challenge>")
		if s := next(d); s != nil && s.XMLName.Local == "response" {
			io.WriteString(c, "<success"+nsAttr+"/>")
		}
	default:
		io.WriteString(c, "<success"+nsAttr+">"+last+"</success>")
	}
}

func (f *fakeServer) wait(t *testing.T) {
	t.Helper()
	select {
	case <-f.done:
	case <-time.After(10 * time.Second):
		t.Fatal("the connection was not closed")
	}
}

// dialTo makes a client whose server is serve at the other end of a pipe.
func dialTo(serve func(net.Conn)) func(context.Context) (net.Conn, error) {
	return func(context.Context) (net.Conn, error) {
		a, b := net.Pipe()
		go serve(b)
		return a, nil
	}
}

// queued is a connection whose writes do not wait for the reader, as TCP's
// do not. On a bare pipe a client that refuses the certificate and a server
// still sending its handshake would each wait for the other to read.
type queued struct {
	net.Conn
	out chan []byte
}

func queue(c net.Conn) *queued {
	q := &queued{c, make(chan []byte, 64)}
	go func() {
		for b := range q.out {
			c.Write(b) // fails once the client has closed
		}
		c.Close()
	}()
	return q
}

func (q *queued) Write(b []byte) (int, error) {
	q.out <- bytes.Clone(b)
	return len(b), nil
}

func (q *queued) Close() error {
	close(q.out)
	return nil
}

func newPair(t *testing.T, f *fakeServer) *Client {
	t.Helper()
	cert, pool := selfSigned(t, "home.test")
	f.cert, f.done = cert, make(chan struct{})
	return &Client{Domain: "home.test", DirectTLS: !f.startTLS, Roots: pool, Dial: dialTo(f.serve)}
}

func TestEachMechanism(t *testing.T) {
	all := []string{"SCRAM-SHA-256-PLUS", "PLAIN", "SCRAM-SHA-1", "SCRAM-SHA-256"}
	for _, c := range []struct {
		name string
		f    fakeServer
		want string
	}{
		{"the best of all", fakeServer{mechs: all}, "SCRAM-SHA-256"},
		{"SHA-1 before PLAIN", fakeServer{mechs: all[:3]}, "SCRAM-SHA-1"},
		{"PLAIN", fakeServer{mechs: all[:2]}, "PLAIN"},
		{"STARTTLS", fakeServer{startTLS: true, mechs: all}, "SCRAM-SHA-256"},
		{"STARTTLS, PLAIN", fakeServer{startTLS: true, mechs: all[:2]}, "PLAIN"},
		{"proof in a challenge", fakeServer{inChallenge: true, mechs: all}, "SCRAM-SHA-256"},
	} {
		for pass, want := range map[string]Answer{testPass: Yes, "wrong": No} {
			f := c.f
			cl := newPair(t, &f)
			got, err := cl.Check(t.Context(), testUser, pass)
			f.wait(t)
			if got != want {
				t.Errorf("%s: answer %v (%v), want %v", c.name, got, err, want)
			}
			if f.mech != c.want {
				t.Errorf("%s: used %q", c.name, f.mech)
			}
			if f.to != "home.test" {
				t.Errorf("%s: stream to %q", c.name, f.to)
			}
			if len(f.after) != 0 {
				t.Errorf("%s: sent %v after the answer", c.name, f.after)
			}
		}
	}
}

func TestCannotTell(t *testing.T) {
	scram := []string{"SCRAM-SHA-256"}
	fail := func(cond string) string { return "<failure" + nsAttr + "><" + cond + "/></failure>" }
	for _, c := range []struct {
		name string
		f    fakeServer
		want error // nil: any
	}{
		{"none of our mechanisms", fakeServer{mechs: []string{"EXTERNAL", "X-OAUTH2"}}, ErrNoMechanism},
		{"no mechanisms at all", fakeServer{features: "<x xmlns='y'/>"}, ErrNoMechanism},
		{"mechanisms of another namespace", fakeServer{features: "<mechanisms xmlns='y'><mechanism>PLAIN</mechanism></mechanisms>"}, ErrNoMechanism},
		{"a lie in the last message", fakeServer{mechs: scram, lie: true}, ErrServerProof},
		{"a lie in a challenge", fakeServer{mechs: scram, lie: true, inChallenge: true}, ErrServerProof},
		{"success without proof", fakeServer{mechs: scram, noProof: true}, ErrServerProof},
		{"success at once", fakeServer{mechs: scram, early: "<success" + nsAttr + "/>"}, ErrServerProof},
		{"no STARTTLS", fakeServer{startTLS: true, noStartTLS: true}, ErrNoTLS},
		{"text behind proceed", fakeServer{startTLS: true, mechs: scram, afterProceed: "<x/>"}, ErrBroken},
		{"temporary failure", fakeServer{mechs: scram, early: fail("temporary-auth-failure")}, nil},
		{"locked out", fakeServer{mechs: scram, early: "<stream:error><policy-violation xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error>"}, nil},
		{"not XML", fakeServer{mechs: scram, early: "<a></b>"}, ErrBroken},
		{"the stream's end", fakeServer{mechs: scram, early: "</stream:stream>"}, ErrClosed},
		{"oversized features", fakeServer{features: "<x xmlns='y'>" + strings.Repeat("a", 1<<20) + "</x>"}, ErrTooMuch},
	} {
		cl := newPair(t, &c.f)
		got, err := cl.Check(t.Context(), testUser, testPass)
		c.f.wait(t)
		if got != CannotTell || err == nil || (c.want != nil && !errors.Is(err, c.want)) {
			t.Errorf("%s: %v, %v; want %v", c.name, got, err, c.want)
		}
		if c.want == ErrNoTLS && c.f.mech != "" {
			t.Errorf("%s: signed in without TLS", c.name)
		}
	}
}

// Servers say in a definite word that an account may not sign in.
func TestDefiniteNo(t *testing.T) {
	for _, cond := range []string{"account-disabled", "credentials-expired", "not-authorized"} {
		f := fakeServer{mechs: []string{"PLAIN"}, early: "<failure" + nsAttr + "><text>x</text><" + cond + "/></failure>"}
		cl := newPair(t, &f)
		if got, err := cl.Check(t.Context(), testUser, testPass); got != No || err == nil {
			t.Errorf("%s: %v, %v", cond, got, err)
		}
		f.wait(t)
	}
}

func TestCertificate(t *testing.T) {
	_, stranger := selfSigned(t, "home.test")
	for name, spoil := range map[string]func(*Client){
		"untrusted":  func(c *Client) { c.Roots = stranger },
		"wrong name": func(c *Client) { c.TLSName = "xmpp.home.test" }, // it names home.test only
	} {
		for _, startTLS := range []bool{false, true} {
			f := fakeServer{startTLS: startTLS, mechs: []string{"PLAIN"}}
			cl := newPair(t, &f)
			cl.Dial = dialTo(func(c net.Conn) { f.serve(queue(c)) })
			spoil(cl)
			got, err := cl.Check(t.Context(), testUser, testPass)
			f.wait(t)
			// The certificate must be the reason, not the time.
			var bad *tls.CertificateVerificationError
			if got != CannotTell || !errors.As(err, &bad) {
				t.Errorf("%s: %v, %v", name, got, err)
			}
			if f.mech != "" {
				t.Errorf("%s: signed in all the same", name)
			}
		}
	}
}

func TestSilentServer(t *testing.T) {
	for name, serve := range map[string]func(net.Conn){
		"reads and says nothing": func(c net.Conn) { io.Copy(io.Discard, c) },
		"does not even read":     func(net.Conn) {},
	} {
		for _, direct := range []bool{true, false} {
			cl := &Client{Domain: "home.test", DirectTLS: direct, Timeout: 50 * time.Millisecond, Dial: dialTo(serve)}
			start := time.Now()
			got, err := cl.Check(t.Context(), testUser, testPass)
			if got != CannotTell || !errors.Is(err, context.DeadlineExceeded) {
				t.Errorf("%s: %v, %v", name, got, err)
			}
			if d := time.Since(start); d > 5*time.Second {
				t.Errorf("%s: took %v", name, d)
			}
		}
	}
}

// A server that never stops talking ends at the bound on bytes.
func TestEndlessServer(t *testing.T) {
	cl := &Client{Domain: "home.test", Dial: dialTo(func(c net.Conn) {
		defer c.Close()
		go io.Copy(io.Discard, c)
		for {
			if _, err := io.WriteString(c, strings.Repeat(" ", 1024)); err != nil {
				return
			}
		}
	})}
	if got, err := cl.Check(t.Context(), testUser, testPass); got != CannotTell || !errors.Is(err, ErrTooMuch) {
		t.Errorf("%v, %v", got, err)
	}
}

// With PLAIN the server knows the password; what it says is not put into
// an error, since errors are logged.
func TestErrorsCarryNoServerText(t *testing.T) {
	const secret = "hunter2"
	for _, early := range []string{
		"<failure" + nsAttr + "><" + secret + "/></failure>",
		"<failure" + nsAttr + "><not-authorized/><text>" + secret + "</text></failure>",
		"<stream:error><" + secret + "/></stream:error>",
		"<" + secret + "></x>",
		"<" + secret + "/>",
	} {
		f := fakeServer{mechs: []string{"PLAIN"}, early: early}
		cl := newPair(t, &f)
		_, err := cl.Check(t.Context(), testUser, secret)
		f.wait(t)
		if err == nil || strings.Contains(err.Error(), secret) {
			t.Errorf("%s: %v", early, err)
		}
	}
}

func TestNotPreparedIsNotAsked(t *testing.T) {
	cl := &Client{Domain: "home.test", Dial: func(context.Context) (net.Conn, error) {
		t.Error("the server was asked")
		return nil, errors.New("no")
	}}
	if got, err := cl.Check(t.Context(), testUser, "a\x00b"); got != No || !errors.Is(err, ErrPassword) {
		t.Errorf("%v, %v", got, err)
	}
}

func TestAnswerZeroIsNotYes(t *testing.T) {
	var a Answer
	if a != CannotTell || slices.Contains([]Answer{Yes, No}, a) {
		t.Error("an answer nobody set must be cannot-tell")
	}
}

// A name with several addresses is a cluster: a node that refuses the
// connection, closes it or says nothing is passed over, and the one that
// answered is asked first the next time. A wrong password is an answer: it
// is asked of one node alone.
func TestCluster(t *testing.T) {
	cert, pool := selfSigned(t, "home.test")
	var asked [5]atomic.Int32
	good := func(n int) func(net.Conn) {
		return func(c net.Conn) {
			asked[n].Add(1)
			(&fakeServer{startTLS: true, mechs: []string{"SCRAM-SHA-256"}, cert: cert, done: make(chan struct{})}).serve(c)
		}
	}
	port := "0"
	var stop []func()
	node := func(n int, serve func(net.Conn)) {
		l, err := net.Listen("tcp", net.JoinHostPort(fmt.Sprintf("127.0.0.%d", n), port))
		if err != nil {
			t.Fatal(err)
		}
		_, port, _ = net.SplitHostPort(l.Addr().String())
		stop = append(stop, func() { l.Close() })
		go func() {
			for {
				c, err := l.Accept()
				if err != nil {
					return
				}
				go serve(c)
			}
		}()
	}
	defer func() {
		for _, f := range stop {
			f()
		}
	}()
	node(4, good(4))
	node(2, func(c net.Conn) { asked[2].Add(1); c.Close() })
	node(3, func(c net.Conn) { asked[3].Add(1); io.Copy(io.Discard, c) })
	// (nobody listens at .1)
	cl := &Client{Address: net.JoinHostPort("nodes", port), Domain: "home.test", Roots: pool, Timeout: 2 * time.Second,
		lookup: func(_ context.Context, host string) ([]string, error) {
			if host != "nodes" {
				t.Errorf("looked up %q", host)
			}
			return []string{"127.0.0.1", "127.0.0.2", "127.0.0.3", "127.0.0.4"}, nil
		}}
	if got, err := cl.Check(t.Context(), testUser, testPass); got != Yes {
		t.Fatalf("three dead nodes and a good one: %v (%v), want yes", got, err)
	}
	if asked[2].Load() != 1 || asked[3].Load() != 1 || asked[4].Load() != 1 {
		t.Errorf("asked %d, %d and %d times, want once each", asked[2].Load(), asked[3].Load(), asked[4].Load())
	}
	if got, err := cl.Check(t.Context(), testUser, "wrong"); got != No {
		t.Errorf("a wrong password: %v (%v), want no", got, err)
	}
	if asked[2].Load() != 1 || asked[3].Load() != 1 || asked[4].Load() != 2 {
		t.Error("the node that answered last was not the first and only one asked")
	}
	stop[0]() // it dies: the others cannot tell either
	got, err := cl.Check(t.Context(), testUser, testPass)
	if got != CannotTell || err == nil || strings.Count(err.Error(), "127.0.0.") < 4 {
		t.Errorf("all dead: %v (%v), want no answer and each node's reason", got, err)
	}
}

// Several servers by name: one whose name is gone, as a stopped container's,
// is passed over, and an address named twice is asked once.
func TestSeveralNames(t *testing.T) {
	names := map[string][]string{"own": {"10.0.0.1"}, "nodes": {"10.0.0.2", "10.0.0.1"}}
	cl := &Client{Address: "gone:5222,own:5222,nodes:5222", lookup: func(_ context.Context, host string) ([]string, error) {
		if a := names[host]; a != nil {
			return a, nil
		}
		return nil, errors.New("no such name")
	}}
	got, _, err := cl.addresses(t.Context())
	if want := []string{"10.0.0.1:5222", "10.0.0.2:5222"}; err != nil || !slices.Equal(got, want) {
		t.Errorf("%v, %v, want %v", got, err, want)
	}
	last := "10.0.0.2:5222"
	cl.last.Store(&last)
	if got, _, _ := cl.addresses(t.Context()); len(got) != 2 || got[0] != last {
		t.Errorf("%v: the one that answered last is not the first", got)
	}
	for _, a := range []string{"gone:5222", "own:5222,nodes"} {
		cl.Address = a
		if got, _, err := cl.addresses(t.Context()); err == nil {
			t.Errorf("%s: %v", a, got)
		}
	}
}

// A node that has lost its database refuses everybody before the challenge,
// as every node does with a name nobody has.
func TestSickNode(t *testing.T) {
	cert, pool := selfSigned(t, "home.test")
	fail := func(cond string) string { return "<failure" + nsAttr + "><" + cond + "/></failure>" }
	const well, sick, dead, patched, shut = "", "not-authorized", "dead", "temporary-auth-failure", "account-disabled"
	for _, c := range []struct {
		name  string
		nodes []string
		pass  string
		want  Answer
		asked []int32 // after a second check of the same
	}{
		{"one node sick, the right password", []string{sick, well}, testPass, Yes, []int32{1, 2}},
		{"the first two sick", []string{sick, sick, well}, testPass, Yes, []int32{1, 1, 2}},
		{"one node sick, a wrong password", []string{sick, well}, "wrong", No, []int32{1, 2}},
		{"a name nobody has, on every node", []string{sick, sick, sick}, testPass, No, []int32{2, 2, 2}},
		{"on one server", []string{sick}, testPass, No, []int32{2}},
		{"one refuses, the other cannot be asked", []string{sick, dead}, testPass, CannotTell, []int32{2, 2}},
		{"sick and saying so", []string{patched, well}, testPass, Yes, []int32{1, 2}},
		{"sick and saying so, on one server", []string{patched}, testPass, CannotTell, []int32{2}},
		{"an account that is shut", []string{shut, well}, testPass, No, []int32{2, 0}},
	} {
		asked := make([]atomic.Int32, len(c.nodes))
		port := "0"
		var hosts []string
		for n, how := range c.nodes {
			hosts = append(hosts, fmt.Sprintf("127.0.1.%d", n+1))
			l, err := net.Listen("tcp", net.JoinHostPort(hosts[n], port))
			if err != nil {
				t.Fatal(err)
			}
			defer l.Close()
			_, port, _ = net.SplitHostPort(l.Addr().String())
			go func() {
				for {
					conn, err := l.Accept()
					if err != nil {
						return
					}
					asked[n].Add(1)
					if how == dead {
						conn.Close()
						continue
					}
					f := &fakeServer{startTLS: true, mechs: []string{"SCRAM-SHA-256"}, cert: cert, done: make(chan struct{})}
					if how != well {
						f.early = fail(how)
					}
					go f.serve(conn)
				}
			}()
		}
		cl := &Client{Address: net.JoinHostPort("nodes", port), Domain: "home.test", Roots: pool, Timeout: 5 * time.Second,
			lookup: func(context.Context, string) ([]string, error) { return hosts, nil }}
		for range 2 {
			got, err := cl.Check(t.Context(), testUser, c.pass)
			if got != c.want || (got == Yes) != (err == nil) || got == No && !errors.Is(err, ErrWrong) {
				t.Errorf("%s: %v (%v), want %v", c.name, got, err, c.want)
			}
		}
		for n := range asked {
			if a := asked[n].Load(); a != c.asked[n] {
				t.Errorf("%s: node %d was asked %d times, want %d", c.name, n+1, a, c.asked[n])
			}
		}
	}
	// a node whose name is gone may know the account: no word of the others'
	// against it is an answer
	l, err := net.Listen("tcp", "127.0.1.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	go func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			go (&fakeServer{startTLS: true, mechs: []string{"SCRAM-SHA-256"}, cert: cert, done: make(chan struct{}), early: fail(sick)}).serve(conn)
		}
	}()
	_, port, _ := net.SplitHostPort(l.Addr().String())
	cl := &Client{Address: "here:" + port + ",gone:" + port, Domain: "home.test", Roots: pool, Timeout: 5 * time.Second,
		lookup: func(_ context.Context, host string) ([]string, error) {
			if host == "gone" {
				return nil, errors.New("no such host")
			}
			return []string{"127.0.1.1"}, nil
		}}
	if got, err := cl.Check(t.Context(), testUser, testPass); got != CannotTell {
		t.Errorf("one refuses, the other's name is gone: %v (%v), want no answer", got, err)
	}
}
