package xmppauth

import (
	"context"
	"encoding/xml"
	"errors"
	"io"
	"net"
	"net/netip"
	"strings"
	"sync"
	"testing"
)

// private is an account's private storage at a fake server.
type private struct {
	mu     sync.Mutex
	kept   string // the mark
	writes int
	get    string // in place of the answer to a get: error, nothing, close
	set    string // error, or nothing: "result" and it is not kept
}

func (p *private) serve(c net.Conn, d *xml.Decoder) {
	p.mu.Lock()
	defer p.mu.Unlock()
	for {
		tok, err := d.Token()
		if err != nil {
			return
		}
		el, ok := tok.(xml.StartElement)
		if !ok {
			continue
		}
		var q struct {
			ID   string    `xml:"id,attr"`
			Type string    `xml:"type,attr"`
			Bind *struct{} `xml:"urn:ietf:params:xml:ns:xmpp-bind bind"`
			Mark *string   `xml:"query>mark"`
		}
		if d.DecodeElement(&q, &el) != nil {
			return
		}
		result := func(body string) {
			io.WriteString(c, "<message><body>something else</body></message><iq type='result' id='"+q.ID+"'>"+body+"</iq>")
		}
		refuse := func() { io.WriteString(c, "<iq type='error' id='"+q.ID+"'><error type='wait'/></iq>") }
		switch {
		case q.Bind != nil:
			result("")
		case q.Type == "set" && p.set == "error", q.Type == "get" && p.get == "error":
			refuse()
		case q.Type == "set":
			if p.set != "nothing" {
				p.kept = *q.Mark // (an empty one deletes, as at Prosody)
				p.writes++
			}
			result("")
		case p.get == "nothing":
			result("")
		case p.get == "close":
			return
		case p.kept == "":
			result("<query xmlns='jabber:iq:private'><mark xmlns='" + nsMark + "'/></query>")
		default:
			result("<query xmlns='jabber:iq:private'><mark xmlns='" + nsMark + "'>" + p.kept + "</mark></query>")
		}
	}
}

// askMark is one check for a mark at a server with p.
func askMark(t *testing.T, p *private, m *Mark) (Answer, error) {
	t.Helper()
	c := newPair(t, &fakeServer{mechs: []string{"SCRAM-SHA-256"}, session: p.serve})
	return c.Check(WithMark(t.Context(), m), testUser, testPass)
}

func TestMark(t *testing.T) {
	p := new(private)
	m := Mark{}
	if a, err := askMark(t, p, &m); a != Yes || err != nil || !m.Read || m.ID != "" || p.writes != 0 {
		t.Fatalf("none, and none to be made: %v %v %+v, %d written", a, err, m, p.writes)
	}
	m = Mark{Make: true}
	if a, err := askMark(t, p, &m); a != Yes || err != nil || !markID.MatchString(m.ID) || m.ID != p.kept || p.writes != 1 {
		t.Fatalf("one to be made: %v %v %+v, kept %q", a, err, m, p.kept)
	}
	first := m.ID
	for _, make := range []bool{false, true} {
		m = Mark{Make: make}
		if a, err := askMark(t, p, &m); a != Yes || err != nil || m.ID != first || p.writes != 1 {
			t.Fatalf("one is there, make %v: %v %v %+v, %d written", make, a, err, m, p.writes)
		}
	}
}

// A doubt is no "none", and nothing is written over it.
func TestMarkDoubt(t *testing.T) {
	for name, p := range map[string]*private{
		"the read is refused": {get: "error"},
		"no element":          {get: "nothing"},
		"the server closes":   {get: "close"},
		"the write fails":     {set: "error"},
		"it is not kept":      {set: "nothing"},
	} {
		m := Mark{Make: true}
		if a, err := askMark(t, p, &m); a != CannotTell || !errors.Is(err, ErrMark) || m.Read || p.writes != 0 {
			t.Errorf("%s: %v %v %+v, %d written", name, a, err, m, p.writes)
		}
	}
}

// What the owner wrote there is no mark, and is replaced where one may be made.
func TestMarkNotOurs(t *testing.T) {
	p := &private{kept: "hello"}
	m := Mark{}
	if a, err := askMark(t, p, &m); a != CannotTell || !errors.Is(err, errNotOurs) || p.kept != "hello" {
		t.Errorf("only read: %v %v, kept %q", a, err, p.kept)
	}
	m = Mark{Make: true}
	if a, err := askMark(t, p, &m); a != Yes || err != nil || m.ID != p.kept || !markID.MatchString(m.ID) {
		t.Errorf("to be made: %v %v %+v, kept %q", a, err, m, p.kept)
	}
}

// Two first sign-ins at once make one mark.
func TestMarkOnce(t *testing.T) {
	p := new(private)
	cert, pool := selfSigned(t, "home.test")
	c := &Client{Domain: "home.test", DirectTLS: true, Roots: pool, Dial: dialTo(func(raw net.Conn) {
		f := &fakeServer{cert: cert, mechs: []string{"SCRAM-SHA-256"}, session: p.serve, done: make(chan struct{})}
		f.serve(raw)
	})}
	g := NewGuard(GuardConfig{Domain: "home.test"}, c.Check)
	var wg sync.WaitGroup
	marks := make([]Mark, 8)
	for i := range marks {
		wg.Go(func() {
			marks[i].Make = true
			ctx, cancel := context.WithTimeout(t.Context(), DefaultTimeout)
			defer cancel()
			client := netip.AddrFrom4([4]byte{192, 0, 2, byte(i)})
			if a, err := g.Check(WithMark(ctx, &marks[i]), strings.ToUpper(testUser)+"@home.test", testPass, client); a != Yes {
				t.Errorf("%v %v", a, err)
			}
		})
	}
	wg.Wait()
	for _, m := range marks {
		if !m.Read || m.ID != p.kept || p.writes != 1 {
			t.Errorf("%+v, kept %q, %d written", m, p.kept, p.writes)
		}
	}
}
