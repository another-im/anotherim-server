package xmppauth

import (
	"context"
	"crypto/rand"
	"encoding/xml"
	"errors"
	"fmt"
	"regexp"
)

// nsMark names the element with an account's mark.
const nsMark = "https://ns.another.im/account-mark/0"

// ErrMark is a mark that cannot be read or written: no word on the account.
var ErrMark = errors.New("the account's mark cannot be had")

// errNotOurs is another text in the mark's place, which only the account's
// owner can have written.
var errNotOurs = fmt.Errorf("%w: what stands there is none of ours", ErrMark)

// markID is what crypto/rand.Text makes. The account's owner can write
// anything there.
var markID = regexp.MustCompile(`^[A-Z2-7]{26,64}$`)

// Mark asks a check for the account's mark besides: a random word in the
// account's private storage (XEP-0049), which goes when the account is
// deleted. So whoever is given the name later has another or none, and what
// is kept elsewhere under the name is not theirs.
type Mark struct {
	Make bool // write one where there is none of ours
	// ID is the mark after an answer Yes, "" where there is none.
	ID   string
	Read bool // the server was asked for it, and answered
}

type markKey struct{}

// WithMark makes a Client.Check under the context read m. One that cannot be
// read makes the answer CannotTell: a doubt is never "none", and nothing is
// written over it. A Guard must have no Cache then, which would answer
// without asking; it lets one try of a name and password wait for the other,
// so two at once make one mark.
func WithMark(ctx context.Context, m *Mark) context.Context {
	return context.WithValue(ctx, markKey{}, m)
}

// mark reads the mark on a stream that has just been authenticated. This is
// the one case where a resource is bound; no presence is sent.
func (s *stream) mark(m *Mark) error {
	s.reset(s.conn)
	if _, err := s.open(); err != nil {
		return fmt.Errorf("%w: %w", ErrMark, err)
	}
	if _, err := s.iq("set", "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><resource>mark-"+rand.Text()+"</resource></bind>"); err != nil {
		return err
	}
	id, err := s.readMark()
	if m.Make && errors.Is(err, errNotOurs) {
		id, err = "", nil
	}
	if err != nil {
		return err
	}
	if id == "" && m.Make {
		// As text: Prosody takes an element without content as "delete it".
		made := rand.Text()
		if _, err := s.iq("set", "<query xmlns='jabber:iq:private'><mark xmlns='"+nsMark+"'>"+made+"</mark></query>"); err != nil {
			return err
		}
		// And it said "result" to that. So what counts is what is there now.
		if id, err = s.readMark(); err != nil {
			return err
		}
		if id != made {
			return fmt.Errorf("%w: the server did not keep it", ErrMark)
		}
	}
	m.ID, m.Read = id, true
	return nil
}

// readMark is the mark that is kept, "" for none.
func (s *stream) readMark() (string, error) {
	got, err := s.iq("get", "<query xmlns='jabber:iq:private'><mark xmlns='"+nsMark+"'/></query>")
	if err != nil {
		return "", err
	}
	// The server answers with what is kept, or with the empty element.
	if got.Query == nil || got.Query.Mark == nil {
		return "", fmt.Errorf("%w: an answer without the element", ErrMark)
	}
	id := *got.Query.Mark
	if id != "" && !markID.MatchString(id) {
		return "", errNotOurs
	}
	return id, nil
}

type iq struct {
	Type  string `xml:"type,attr"`
	Query *struct {
		Mark *string `xml:"https://ns.another.im/account-mark/0 mark"`
	} `xml:"jabber:iq:private query"`
}

// iq asks and waits for the answer; what else the server sends is passed over.
func (s *stream) iq(kind, body string) (*iq, error) {
	id := rand.Text()
	if err := s.write("<iq type='" + kind + "' id='" + id + "'>" + body + "</iq>"); err != nil {
		return nil, fmt.Errorf("%w: %w", ErrMark, err)
	}
	for {
		el, err := s.next()
		if err != nil {
			return nil, fmt.Errorf("%w: %w", ErrMark, err)
		}
		ours := false
		for _, a := range el.Attr {
			ours = ours || a.Name == xml.Name{Local: "id"} && a.Value == id
		}
		if !ours || el.Name.Local != "iq" {
			if _, err := s.element(el); err != nil {
				return nil, fmt.Errorf("%w: %w", ErrMark, err)
			}
			continue
		}
		got := new(iq)
		if err := s.dec.DecodeElement(got, &el); err != nil {
			return nil, fmt.Errorf("%w: %w", ErrMark, plainly(err))
		}
		if got.Type != "result" {
			return nil, fmt.Errorf("%w: the server refused", ErrMark)
		}
		return got, nil
	}
}
