// Package xmppauth checks a person's password against the XMPP server, for
// the mail server's sign-in: the password of the mailbox is the XMPP
// password (docs of deltagram 0.1, "Signing in to the mailbox"). Client
// asks the server, Guard stands before it with the bounds on guessing and
// a short memory of good answers. Nothing here is written to disk, and no
// error carries a password or anything the server said after it got one.
package xmppauth

import (
	"bufio"
	"context"
	"crypto/rand"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net"
	"slices"
	"strings"
	"sync/atomic"
	"time"
)

// Answer is what is known of a password. The zero value is CannotTell, so
// that an answer nobody set lets nobody in.
type Answer int

const (
	CannotTell Answer = iota
	No
	Yes
)

func (a Answer) String() string {
	switch a {
	case No:
		return "no"
	case Yes:
		return "yes"
	}
	return "cannot tell"
}

var (
	ErrWrong       = errors.New("the XMPP server refused the name or the password")
	ErrNoMechanism = errors.New("the XMPP server offers neither SCRAM-SHA-256, SCRAM-SHA-1 nor PLAIN")
	ErrNoTLS       = errors.New("the XMPP server offers no STARTTLS")
	ErrTooMuch     = errors.New("the XMPP server sent too much")
	ErrClosed      = errors.New("the XMPP server closed the stream")
	ErrBroken      = errors.New("the XMPP server's answer cannot be read")
	// errUnseen is ErrWrong before the server has shown a challenge, so before
	// it has seen a proof of the password.
	errUnseen = fmt.Errorf("%w, before any challenge", ErrWrong)
)

const (
	nsStreams = "http://etherx.jabber.org/streams"
	nsTLS     = "urn:ietf:params:xml:ns:xmpp-tls"
	nsSASL    = "urn:ietf:params:xml:ns:xmpp-sasl"
)

// The defaults of Client.
const (
	DefaultTimeout = 8 * time.Second
	// maxBytes is all a server may send in one check, features included.
	maxBytes = 64 << 10
)

// Client asks an XMPP server whether a password is right: it opens a
// stream over TLS, runs SASL and closes the stream at the answer. It binds
// no resource, so there is no session and no presence, but for WithMark.
type Client struct {
	// Address is host:port of the server's client port, or several with
	// commas. More than one, or a name with several addresses, is a cluster:
	// any node may answer (see Check).
	Address string
	Domain  string // the XMPP domain (see ValidDomain)
	// TLSName is the name the certificate must carry, Domain when empty.
	TLSName string
	// DirectTLS: TLS from the first byte (XEP-0368), else STARTTLS.
	DirectTLS bool
	Roots     *x509.CertPool // nil: the system's
	Timeout   time.Duration  // of a whole check, DefaultTimeout when 0
	// Dial replaces the connection to Address (tests).
	Dial func(context.Context) (net.Conn, error)
	// lookup replaces the resolver (tests).
	lookup func(context.Context, string) ([]string, error)
	last   atomic.Pointer[string] // the address that answered last
}

// Check asks for the account name (as PrepareName makes it). Every answer
// but Yes comes with its reason. Where Address has several addresses, one
// that cannot tell is no answer and the next is asked, each with its share of
// the time that is left; the one that answered last comes first, so a node
// that is gone costs its share once and not at every sign-in.
//
// A server refuses a name nobody has before the SCRAM challenge, and one that
// has lost its database refuses everybody there, in the same words. So that
// refusal counts as No when every address says it, and never puts its address
// first; a node that knows the account shows a challenge, and its word holds.
// On one server the two cannot be told apart from here: it has to say
// temporary-auth-failure, which is CannotTell. (That no answer were made of
// it instead would tell strangers which accounts there are.)
func (c *Client) Check(ctx context.Context, name, password string) (Answer, error) {
	password, err := PreparePassword(password)
	if err != nil {
		return No, err
	}
	if err := ValidDomain(c.Domain); err != nil {
		return CannotTell, err
	}
	timeout := c.Timeout
	if timeout <= 0 {
		timeout = DefaultTimeout
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	if c.Dial != nil {
		return c.ask(ctx, c.Dial, name, password)
	}
	addresses, gone, err := c.addresses(ctx)
	if err != nil {
		return CannotTell, fmt.Errorf("looking up the XMPP server: %w", err)
	}
	var why []error
	unseen := 0
	for i, a := range addresses {
		until, _ := ctx.Deadline()
		share, done := context.WithTimeout(ctx, time.Until(until)/time.Duration(len(addresses)-i))
		answer, err := c.ask(share, func(ctx context.Context) (net.Conn, error) {
			return new(net.Dialer).DialContext(ctx, "tcp", a)
		}, name, password)
		done()
		if errors.Is(err, errUnseen) {
			unseen++
		} else if answer != CannotTell {
			c.last.Store(&a)
			return answer, err
		}
		if len(addresses) > 1 {
			err = fmt.Errorf("%s: %w", a, err)
		}
		why = append(why, err)
	}
	if unseen == len(addresses) && !gone {
		return No, errUnseen
	}
	return CannotTell, errors.Join(why...)
}

// addresses are Address's, each as host:port, the one that answered last
// first, and whether a name among them has none.
func (c *Client) addresses(ctx context.Context) (all []string, gone bool, err error) {
	lookup := c.lookup
	if lookup == nil {
		lookup = net.DefaultResolver.LookupHost
	}
	var why []error
	for _, address := range strings.Split(c.Address, ",") {
		host, port, err := net.SplitHostPort(address)
		if err != nil {
			return nil, false, err
		}
		hosts, err := lookup(ctx, host)
		if err != nil { // (a container that is stopped has no name)
			why = append(why, err)
		}
		for _, h := range hosts {
			a := net.JoinHostPort(h, port)
			if last := c.last.Load(); slices.Contains(all, a) {
				continue
			} else if last != nil && *last == a {
				all = slices.Insert(all, 0, a)
			} else {
				all = append(all, a)
			}
		}
	}
	if len(all) == 0 {
		return nil, true, errors.Join(why...)
	}
	return all, len(why) > 0, nil
}

// ask is one check on one connection.
func (c *Client) ask(ctx context.Context, dial func(context.Context) (net.Conn, error), name, password string) (Answer, error) {
	raw, err := dial(ctx)
	if err != nil {
		return CannotTell, fmt.Errorf("connecting to the XMPP server: %w", err)
	}
	defer raw.Close()
	// The one bound on time: every read and write ends with the connection.
	defer context.AfterFunc(ctx, func() { raw.Close() })()

	s := &stream{domain: c.Domain, left: maxBytes}
	answer, err := c.check(ctx, s, raw, name, password)
	if answer == CannotTell && ctx.Err() != nil {
		return CannotTell, fmt.Errorf("the XMPP server did not answer in time: %w", ctx.Err())
	}
	if answer != CannotTell {
		raw.SetWriteDeadline(time.Now().Add(time.Second))
		io.WriteString(s.conn, "</stream:stream>")
	}
	return answer, err
}

func (c *Client) check(ctx context.Context, s *stream, raw net.Conn, name, password string) (Answer, error) {
	answer, err := c.sign(ctx, s, raw, name, password)
	if m, _ := ctx.Value(markKey{}).(*Mark); m != nil && answer == Yes {
		if err := s.mark(m); err != nil {
			return CannotTell, err
		}
	}
	return answer, err
}

func (c *Client) sign(ctx context.Context, s *stream, raw net.Conn, name, password string) (Answer, error) {
	cfg := &tls.Config{ServerName: c.TLSName, RootCAs: c.Roots, MinVersion: tls.VersionTLS12}
	if cfg.ServerName == "" {
		cfg.ServerName = c.Domain
	}
	if c.DirectTLS {
		cfg.NextProtos = []string{"xmpp-client"}
	} else {
		s.reset(raw)
		if err := s.startTLS(); err != nil {
			return CannotTell, err
		}
	}
	conn := tls.Client(raw, cfg)
	if err := conn.HandshakeContext(ctx); err != nil {
		return CannotTell, fmt.Errorf("TLS with the XMPP server: %w", err)
	}
	s.reset(conn)
	f, err := s.open()
	if err != nil {
		return CannotTell, err
	}
	offered := f.Mechanisms.Names
	switch {
	case slices.Contains(offered, "SCRAM-SHA-256"):
		return s.scram("SCRAM-SHA-256", newScram(sha256.New, name, password, rand.Text()))
	case slices.Contains(offered, "SCRAM-SHA-1"):
		return s.scram("SCRAM-SHA-1", newScram(sha1.New, name, password, rand.Text()))
	case slices.Contains(offered, "PLAIN"):
		return s.plain(name, password)
	}
	return CannotTell, ErrNoMechanism
}

// stream is one connection's XML stream, read within a bound on bytes.
type stream struct {
	domain string
	conn   net.Conn
	left   int
	buf    *bufio.Reader
	dec    *xml.Decoder
}

// reset begins a new stream on conn; the bound on bytes goes on counting.
func (s *stream) reset(conn net.Conn) {
	s.conn = conn
	s.buf = bufio.NewReader(&bounded{conn, &s.left})
	s.dec = xml.NewDecoder(s.buf) // reads s.buf by the byte, never ahead
}

type bounded struct {
	r    io.Reader
	left *int
}

func (b *bounded) Read(p []byte) (int, error) {
	if *b.left <= 0 {
		return 0, ErrTooMuch
	}
	n, err := b.r.Read(p[:min(len(p), *b.left)])
	*b.left -= n
	return n, err
}

// features is what we read of <stream:features/>.
type features struct {
	StartTLS   *struct{} `xml:"urn:ietf:params:xml:ns:xmpp-tls starttls"`
	Mechanisms struct {
		Names []string `xml:"mechanism"`
	} `xml:"urn:ietf:params:xml:ns:xmpp-sasl mechanisms"`
}

// element is any other answer.
type element struct {
	XMLName  xml.Name
	Text     string `xml:",chardata"`
	Children []struct {
		XMLName xml.Name
	} `xml:",any"`
}

// plainly turns a fault of reading into one of our own errors: the
// decoder's quote what the server sent.
func plainly(err error) error {
	switch {
	case errors.Is(err, ErrTooMuch):
		return ErrTooMuch
	case errors.Is(err, io.EOF):
		return ErrClosed
	}
	return ErrBroken
}

func (s *stream) write(text string) error {
	if _, err := io.WriteString(s.conn, text); err != nil {
		return ErrClosed
	}
	return nil
}

// next is the next element's beginning.
func (s *stream) next() (xml.StartElement, error) {
	for {
		tok, err := s.dec.Token()
		if err != nil {
			return xml.StartElement{}, plainly(err)
		}
		switch tok := tok.(type) {
		case xml.StartElement:
			return tok, nil
		case xml.EndElement:
			return xml.StartElement{}, ErrClosed
		case xml.Directive:
			return xml.StartElement{}, ErrBroken
		}
	}
}

// open sends our stream header and reads the server's and its features.
func (s *stream) open() (*features, error) {
	err := s.write("<?xml version='1.0'?><stream:stream to='" + s.domain +
		"' xmlns='jabber:client' xmlns:stream='" + nsStreams + "' version='1.0'>")
	if err != nil {
		return nil, err
	}
	el, err := s.next()
	if err != nil {
		return nil, err
	}
	if el.Name != (xml.Name{Space: nsStreams, Local: "stream"}) {
		return nil, ErrBroken
	}
	if el, err = s.next(); err != nil {
		return nil, err
	}
	if el.Name != (xml.Name{Space: nsStreams, Local: "features"}) {
		_, err := s.element(el)
		if err == nil {
			err = ErrBroken
		}
		return nil, err
	}
	f := new(features)
	if err := s.dec.DecodeElement(f, &el); err != nil {
		return nil, plainly(err)
	}
	return f, nil
}

// element reads the rest of an element; a stream error is an error.
func (s *stream) element(start xml.StartElement) (*element, error) {
	e := new(element)
	if err := s.dec.DecodeElement(e, &start); err != nil {
		return nil, plainly(err)
	}
	if e.XMLName == (xml.Name{Space: nsStreams, Local: "error"}) {
		return nil, fmt.Errorf("%w: %s", ErrClosed, e.condition())
	}
	return e, nil
}

func (s *stream) answer() (*element, error) {
	start, err := s.next()
	if err != nil {
		return nil, err
	}
	return s.element(start)
}

func (s *stream) startTLS() error {
	f, err := s.open()
	if err != nil {
		return err
	}
	if f.StartTLS == nil {
		return ErrNoTLS
	}
	if err := s.write("<starttls xmlns='" + nsTLS + "'/>"); err != nil {
		return err
	}
	e, err := s.answer()
	if err != nil {
		return err
	}
	// What came in the clear behind <proceed/> must not be read as if it
	// had come through TLS.
	if e.XMLName != (xml.Name{Space: nsTLS, Local: "proceed"}) || s.buf.Buffered() > 0 {
		return ErrBroken
	}
	return nil
}

func (s *stream) auth(mechanism, text string) (*element, error) {
	err := s.write("<auth xmlns='" + nsSASL + "' mechanism='" + mechanism + "'>" +
		base64.StdEncoding.EncodeToString([]byte(text)) + "</auth>")
	if err != nil {
		return nil, err
	}
	return s.answer()
}

func (s *stream) respond(text string) (*element, error) {
	err := s.write("<response xmlns='" + nsSASL + "'>" +
		base64.StdEncoding.EncodeToString([]byte(text)) + "</response>")
	if err != nil {
		return nil, err
	}
	return s.answer()
}

// plain runs PLAIN; it is reached over TLS only.
func (s *stream) plain(name, password string) (Answer, error) {
	e, err := s.auth("PLAIN", "\x00"+name+"\x00"+password)
	if err != nil {
		return CannotTell, err
	}
	if e.sasl("success") {
		return Yes, nil
	}
	return e.refusal()
}

func (s *stream) scram(mechanism string, sc *scram) (Answer, error) {
	e, err := s.auth(mechanism, sc.first())
	if err != nil {
		return CannotTell, err
	}
	if e.sasl("success") {
		return CannotTell, ErrServerProof
	}
	if !e.sasl("challenge") {
		answer, err := e.refusal()
		if e.condition() == "not-authorized" && answer == No {
			err = errUnseen
		}
		return answer, err
	}
	final, err := sc.final(e.data())
	if err != nil {
		return CannotTell, err
	}
	if e, err = s.respond(final); err != nil {
		return CannotTell, err
	}
	if e.sasl("success") {
		if err := sc.verify(e.data()); err != nil {
			return CannotTell, err
		}
		return Yes, nil
	}
	if !e.sasl("challenge") {
		return e.refusal()
	}
	// The server's proof in a challenge of its own, then the success.
	if err := sc.verify(e.data()); err != nil {
		return CannotTell, err
	}
	if e, err = s.respond(""); err != nil {
		return CannotTell, err
	}
	if e.sasl("success") {
		return Yes, nil
	}
	return e.refusal()
}

func (e *element) sasl(name string) bool {
	return e.XMLName == xml.Name{Space: nsSASL, Local: name}
}

// data is the element's base64 text, "" where it is none.
func (e *element) data() string {
	b, err := base64.StdEncoding.DecodeString(strings.TrimSpace(e.Text))
	if err != nil {
		return ""
	}
	return string(b)
}

// refusal is the answer of an element that is no success.
func (e *element) refusal() (Answer, error) {
	if !e.sasl("failure") {
		return CannotTell, ErrBroken
	}
	switch cond := e.condition(); cond {
	case "not-authorized":
		return No, ErrWrong
	case "account-disabled", "credentials-expired":
		return No, fmt.Errorf("%w: %s", ErrWrong, cond)
	default:
		return CannotTell, fmt.Errorf("the XMPP server could not check the password: %s", cond)
	}
}

// conditions are the error conditions of RFC 6120 (§4.9.3, §6.5) that may
// be named in our errors.
var conditions = []string{
	// SASL
	"aborted", "account-disabled", "credentials-expired", "encryption-required",
	"incorrect-encoding", "invalid-authzid", "invalid-mechanism", "malformed-request",
	"mechanism-too-weak", "not-authorized", "temporary-auth-failure",
	// streams
	"bad-format", "conflict", "connection-timeout", "host-gone", "host-unknown",
	"internal-server-error", "invalid-namespace", "invalid-xml", "not-well-formed",
	"policy-violation", "remote-connection-failed", "reset", "resource-constraint",
	"restricted-xml", "see-other-host", "system-shutdown", "undefined-condition",
	"unsupported-version",
}

// condition is the known condition among e's children. The server's own
// words are left out: after PLAIN it knows the password, and errors go to
// the log.
func (e *element) condition() string {
	for _, c := range e.Children {
		if slices.Contains(conditions, c.XMLName.Local) {
			return c.XMLName.Local
		}
	}
	return "no known reason"
}
