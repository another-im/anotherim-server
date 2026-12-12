package main

import (
	"bufio"
	"encoding/xml"
	"io"
)

// elem: a stanza or a stream-level element, whole
type elem struct {
	Name     string
	Attrs    []xml.Attr
	Text     string
	Children []*elem
}

func (e *elem) attr(n string) string {
	for _, a := range e.Attrs {
		if a.Name.Local == n {
			return a.Value
		}
	}
	return ""
}

func (e *elem) child(n string) *elem {
	for _, c := range e.Children {
		if c.Name == n {
			return c
		}
	}
	return nil
}

// reader: the server's stream; a new decoder per stream header (the
// restart after SASL), over one buffered reader so no byte is lost
type reader struct {
	br *bufio.Reader
	d  *xml.Decoder
}

func newReader(br *bufio.Reader) *reader { return &reader{br: br} }

func (r *reader) header() error {
	r.d = xml.NewDecoder(r.br)
	for {
		t, err := r.d.Token()
		if err != nil {
			return err
		}
		if se, ok := t.(xml.StartElement); ok && se.Name.Local == "stream" {
			return nil
		}
	}
}

// next: the stream's next top-level element; io.EOF when the stream ends
func (r *reader) next() (*elem, error) {
	for {
		t, err := r.d.Token()
		if err != nil {
			return nil, err
		}
		switch t := t.(type) {
		case xml.StartElement:
			return r.build(t)
		case xml.EndElement:
			return nil, io.EOF
		}
	}
}

func (r *reader) build(se xml.StartElement) (*elem, error) {
	e := &elem{Name: se.Name.Local, Attrs: se.Attr}
	for {
		t, err := r.d.Token()
		if err != nil {
			return nil, err
		}
		switch t := t.(type) {
		case xml.StartElement:
			c, err := r.build(t)
			if err != nil {
				return nil, err
			}
			e.Children = append(e.Children, c)
		case xml.CharData:
			e.Text += string(t)
		case xml.EndElement:
			return e, nil
		}
	}
}
