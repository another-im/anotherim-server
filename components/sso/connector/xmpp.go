// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"cmp"
	"context"
	"crypto/rand"
	"crypto/sha1"
	"encoding/hex"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"strings"
	"sync"
	"time"
)

// Server is the XMPP server, reached as a component (XEP-0114) and told
// what to do by XEP-0133's commands, which ejabberd, Prosody and Openfire
// all have. The connection is made again whenever it ends.
type Server struct {
	Address string // host:port of the component listener
	Login   string // host:port where a client logs in, by TLS from the first byte (Opens)
	Name    string // this component: sso.<domain>
	Domain  string
	Secret  string
	Log     *slog.Logger
	OnUp    func() // called after each new connection
	Nodes   bool   // Address names every node of a cluster (ShutEverywhere)
	pace    int    // so many times faster, for the tests

	mu      sync.Mutex
	conn    net.Conn
	waiting map[string]chan *stanza
	heard   time.Time // when something last came
	last    string    // the node that was no good: the others are tried before it
}

var (
	errAway   = errors.New("the XMPP server is away")
	errExists = errors.New("the account exists")
)

// refused is the server's own no, in its words.
type refused struct{ why string }

func (r refused) Error() string { return "the XMPP server refused: " + r.why }

// how long one answer may take
const answerIn = 20 * time.Second

// The server is asked every pingEvery whether it is there. A connection on
// which nothing came for deadAfter is given up: the host at its other end is
// gone without a word, and in a cluster another node takes the next one.
// (Not sooner: a server may be busy for longer than one answer takes.)
const (
	pingEvery = 10 * time.Second
	deadAfter = 45 * time.Second
)

type stanza struct {
	XMLName xml.Name
	ID      string `xml:"id,attr"`
	From    string `xml:"from,attr"`
	Type    string `xml:"type,attr"`
	Command struct {
		Session string `xml:"sessionid,attr"`
		Status  string `xml:"status,attr"`
		Notes   []struct {
			Type string `xml:"type,attr"`
			Text string `xml:",chardata"`
		} `xml:"note"`
		Fields []struct {
			Var string `xml:"var,attr"`
		} `xml:"x>field"`
	} `xml:"command"`
	Error struct {
		Text  string `xml:"text"`
		Parts []struct {
			XMLName xml.Name
		} `xml:",any"`
	} `xml:"error"`
}

func (s *stanza) condition() string {
	if len(s.Error.Parts) > 0 {
		return s.Error.Parts[0].XMLName.Local
	}
	return "error"
}

// Run keeps the connection until ctx ends.
func (s *Server) Run(ctx context.Context) {
	pause := time.Second
	for ctx.Err() == nil {
		began := time.Now()
		err := s.session(ctx)
		if ctx.Err() != nil {
			return
		}
		s.Log.Warn("no connection to the XMPP server", "err", err)
		if time.Since(began) > time.Minute {
			pause = time.Second
		}
		select {
		case <-ctx.Done():
		case <-time.After(pause):
		}
		pause = min(pause*2, 30*time.Second)
	}
}

func (s *Server) session(ctx context.Context) error {
	d := net.Dialer{Timeout: 10 * time.Second}
	c, err := s.dial(ctx, &d)
	if err != nil {
		return err
	}
	defer c.Close()
	defer context.AfterFunc(ctx, func() { c.Close() })()
	c.SetDeadline(time.Now().Add(answerIn))
	if _, err := fmt.Fprintf(c, "<?xml version='1.0'?><stream:stream xmlns='jabber:component:accept' xmlns:stream='http://etherx.jabber.org/streams' to='%s'>", esc(s.Name)); err != nil {
		return err
	}
	dec := xml.NewDecoder(c)
	start, err := nextStart(dec)
	if err != nil {
		return err
	}
	id := ""
	for _, a := range start.Attr {
		if a.Name.Local == "id" {
			id = a.Value
		}
	}
	if start.Name.Local != "stream" || id == "" {
		return errors.New("no stream with an id was answered")
	}
	sum := sha1.Sum([]byte(id + s.Secret)) // XEP-0114 fixes the hash
	if _, err := fmt.Fprintf(c, "<handshake>%s</handshake>", hex.EncodeToString(sum[:])); err != nil {
		return err
	}
	if start, err = nextStart(dec); err != nil {
		return err
	}
	if start.Name.Local != "handshake" {
		return fmt.Errorf("the handshake was answered with <%s>: the secret or the name is not the server's", start.Name.Local)
	}
	if err := dec.Skip(); err != nil {
		return err
	}
	c.SetDeadline(time.Time{})

	s.mu.Lock()
	s.conn, s.waiting, s.heard = c, map[string]chan *stanza{}, time.Now()
	s.mu.Unlock()
	s.Log.Info("connected to the XMPP server", "as", s.Name, "at", c.RemoteAddr().String())
	stop := make(chan struct{})
	defer func() {
		close(stop)
		s.mu.Lock()
		for _, w := range s.waiting {
			close(w)
		}
		s.conn, s.waiting = nil, nil
		s.mu.Unlock()
	}()
	go func() {
		t := time.NewTicker(pingEvery / time.Duration(max(s.pace, 1)))
		defer t.Stop()
		for {
			select {
			case <-stop:
				return
			case <-t.C:
				s.mu.Lock()
				silent := time.Since(s.heard)
				s.mu.Unlock()
				if silent > deadAfter/time.Duration(max(s.pace, 1)) {
					s.Log.Warn("nothing comes from the XMPP server any more", "since", silent.Round(time.Second))
					s.giveUp()
					return
				}
				if s.write(fmt.Sprintf("<iq type='get' id='ping' from='%s' to='%s'><ping xmlns='urn:xmpp:ping'/></iq>", esc(s.Name), esc(s.Domain))) != nil {
					c.Close()
				}
			}
		}
	}()
	if s.OnUp != nil {
		go s.OnUp()
	}
	for {
		start, err := nextStart(dec)
		if err != nil {
			return err
		}
		if start.Name.Local == "error" {
			return errors.New("the server ended the stream with an error")
		}
		var st stanza
		if err := dec.DecodeElement(&st, &start); err != nil {
			return err
		}
		s.mu.Lock()
		s.heard = time.Now()
		s.mu.Unlock()
		s.take(&st)
	}
}

func nextStart(dec *xml.Decoder) (xml.StartElement, error) {
	for {
		t, err := dec.Token()
		if err != nil {
			return xml.StartElement{}, err
		}
		switch t := t.(type) {
		case xml.StartElement:
			return t.Copy(), nil
		case xml.EndElement:
			return xml.StartElement{}, io.EOF
		}
	}
}

func (s *Server) take(st *stanza) {
	if st.XMLName.Local != "iq" {
		return // nobody is listened to here
	}
	switch st.Type {
	case "result", "error":
		if st.From != s.Domain {
			return
		}
		if st.Type == "error" && st.astray() {
			s.Log.Warn("the XMPP server does not know its own domain", "answer", st.condition())
			s.giveUp()
			return // (whoever waits is told that the server is away)
		}
		s.mu.Lock()
		w := s.waiting[st.ID]
		delete(s.waiting, st.ID)
		s.mu.Unlock()
		if w != nil {
			w <- st
		}
	default: // a question to a component that offers nothing
		s.write(fmt.Sprintf("<iq type='error' id='%s' from='%s' to='%s'><error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>",
			esc(st.ID), esc(s.Name), esc(st.From)))
	}
}

// astray: the server looks for its own domain among others'. A node of a
// cluster can lose it when the nodes lost sight of one another for a moment;
// it stays connected and can do nothing.
func (s *stanza) astray() bool { return strings.HasPrefix(s.condition(), "remote-server-") }

// giveUp ends the connection; the next one goes to another node, if there is one.
func (s *Server) giveUp() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.conn != nil {
		s.last, _, _ = net.SplitHostPort(s.conn.RemoteAddr().String())
		s.conn.Close()
	}
}

// dial connects to the server; in a cluster to the first of its nodes that
// takes it, the one given up last after all others.
func (s *Server) dial(ctx context.Context, d *net.Dialer) (net.Conn, error) {
	if !s.Nodes {
		return d.DialContext(ctx, "tcp", s.Address)
	}
	host, port, err := net.SplitHostPort(s.Address)
	if err != nil {
		return nil, err
	}
	all, err := net.DefaultResolver.LookupHost(ctx, host)
	if err != nil {
		return nil, err
	}
	s.mu.Lock()
	last := s.last
	s.mu.Unlock()
	var errs []error
	for _, at := range lastOf(all, last) {
		c, err := d.DialContext(ctx, "tcp", net.JoinHostPort(at, port))
		if err == nil {
			return c, nil
		}
		errs = append(errs, err)
	}
	return nil, errors.Join(errs...)
}

// lastOf puts one of the addresses behind the others.
func lastOf(all []string, one string) (in []string) {
	for _, at := range all {
		if at != one {
			in = append(in, at)
		}
	}
	if len(in) < len(all) {
		in = append(in, one)
	}
	return in
}

func (s *Server) write(what string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.conn == nil {
		return errAway
	}
	s.conn.SetWriteDeadline(time.Now().Add(answerIn))
	_, err := io.WriteString(s.conn, what)
	return err
}

// Up says whether the component is connected.
func (s *Server) Up() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.conn != nil
}

func (s *Server) ask(ctx context.Context, payload string) (*stanza, error) {
	id := randomText(12)
	w := make(chan *stanza, 1)
	s.mu.Lock()
	if s.conn == nil {
		s.mu.Unlock()
		return nil, errAway
	}
	s.waiting[id] = w
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		delete(s.waiting, id)
		s.mu.Unlock()
	}()
	if err := s.write(fmt.Sprintf("<iq type='set' id='%s' from='%s' to='%s'>%s</iq>", id, esc(s.Name), esc(s.Domain), payload)); err != nil {
		return nil, errAway
	}
	ctx, cancel := context.WithTimeout(ctx, answerIn)
	defer cancel()
	select {
	case <-ctx.Done():
		return nil, errAway
	case st, ok := <-w:
		if !ok {
			return nil, errAway
		}
		if st.Type == "error" {
			if st.condition() == "conflict" {
				return nil, errExists
			}
			return nil, refused{strings.TrimSpace(st.condition() + " " + st.Error.Text)}
		}
		return st, nil
	}
}

const admin = "http://jabber.org/protocol/admin"

// command runs one command of XEP-0133: its form is asked for, and answered
// with those of the values it has a field for. (The three servers do not
// agree whether end-user-session takes one address or several.)
func (s *Server) command(ctx context.Context, name string, values map[string]string) error {
	return s.run(ctx, admin+"#"+name, name, values)
}

func (s *Server) run(ctx context.Context, node, name string, values map[string]string) error {
	form, err := s.ask(ctx, fmt.Sprintf("<command xmlns='http://jabber.org/protocol/commands' node='%s' action='execute'/>", node))
	if err != nil {
		return err
	}
	var b strings.Builder
	fmt.Fprintf(&b, "<command xmlns='http://jabber.org/protocol/commands' node='%s' sessionid='%s' action='complete'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' type='hidden'><value>%s</value></field>",
		node, esc(form.Command.Session), admin)
	filled := 0
	for _, f := range form.Command.Fields {
		if v, ok := values[f.Var]; ok {
			fmt.Fprintf(&b, "<field var='%s'><value>%s</value></field>", esc(f.Var), esc(v))
			filled++
		}
	}
	if filled == 0 {
		return refused{name + ": the server's form has none of the fields of XEP-0133"}
	}
	b.WriteString("</x></command>")
	done, err := s.ask(ctx, b.String())
	if err != nil {
		return err
	}
	for _, n := range done.Command.Notes {
		// Prosody notes as information what it could not do; that somebody had no session to end is no failure
		if n.Type != "error" && (name == "end-user-session" || !strings.Contains(n.Text, "could not be")) {
			continue
		}
		// Prosody and Openfire say it in words
		if name == "add-user" && strings.Contains(strings.ToLower(n.Text), "already exists") {
			return errExists
		}
		return refused{name + ": " + n.Text}
	}
	if done.Command.Status != "completed" {
		return refused{name + ": not completed, but " + done.Command.Status}
	}
	return nil
}

func (s *Server) jid(name string) string { return name + "@" + s.Domain }

// Add makes an account; errExists when there is one.
func (s *Server) Add(ctx context.Context, name, password string) error {
	return s.command(ctx, "add-user", map[string]string{"accountjid": s.jid(name), "password": password, "password-verify": password})
}

func (s *Server) end(ctx context.Context, name string) error {
	return s.command(ctx, "end-user-session", map[string]string{"accountjid": s.jid(name), "accountjids": s.jid(name)})
}

// SetPassword gives the account another password and ends its sessions.
func (s *Server) SetPassword(ctx context.Context, name, password string) error {
	if err := s.command(ctx, "change-user-password", map[string]string{"accountjid": s.jid(name), "password": password}); err != nil {
		return err
	}
	return s.end(ctx, name)
}

// Shut disables the account and ends its sessions; again does no harm.
func (s *Server) Shut(ctx context.Context, name string) error {
	if err := s.command(ctx, "disable-user", map[string]string{"accountjids": s.jid(name)}); err != nil {
		return err
	}
	return s.end(ctx, name)
}

func (s *Server) Open(ctx context.Context, name string) error {
	return s.command(ctx, "reenable-user", map[string]string{"accountjids": s.jid(name)})
}

// ShutEverywhere shuts these at every node of a cluster by itself. One node
// tells the others, but not those it has lost sight of: there a session goes
// on, and what that node remembers (cache_life_time) still lets people in. So
// each address of the server's name is gone to for a moment, but for the one
// we are connected to. ejabberd answers a component on the node it asked at.
func (s *Server) ShutEverywhere(ctx context.Context, names []string) error {
	if !s.Nodes { // (one server takes a component once: Openfire would end the other connection)
		return nil
	}
	host, port, err := net.SplitHostPort(s.Address)
	if err != nil {
		return err
	}
	all, err := net.DefaultResolver.LookupHost(ctx, host)
	if err != nil {
		return err
	}
	s.mu.Lock()
	here := ""
	if s.conn != nil {
		here, _, _ = net.SplitHostPort(s.conn.RemoteAddr().String())
	}
	s.mu.Unlock()
	var errs []error
	for _, at := range all {
		if at == here {
			continue
		}
		if err := s.at(ctx, net.JoinHostPort(at, port), func(one *Server) (err error) {
			for _, name := range names {
				err = errors.Join(err, one.Shut(ctx, name))
			}
			return err
		}); err != nil {
			errs = append(errs, fmt.Errorf("%s: %w", at, err))
		}
	}
	return errors.Join(errs...)
}

// at does something over a connection of its own to one address.
func (s *Server) at(ctx context.Context, address string, do func(one *Server) error) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	up, ended := make(chan struct{}), make(chan error, 1)
	one := &Server{Address: address, Name: s.Name, Domain: s.Domain, Secret: s.Secret, Log: slog.New(slog.DiscardHandler), OnUp: func() { close(up) }}
	go func() { ended <- one.session(ctx) }()
	select {
	case err := <-ended:
		return cmp.Or(err, errAway)
	case <-up:
		return do(one)
	}
}

// errKeepsMore: a limit on messages under what the account keeps would delete
// the oldest; the server sets none such without the operator's yes.
var errKeepsMore = errors.New("the account keeps more than that, and the oldest would be deleted")

// Limit gives an account a limit of its own (files or messages), by the
// command quota.sh runs, which the server's quota module has for us alone.
func (s *Server) Limit(ctx context.Context, name, what, limit string) error {
	err := s.run(ctx, "api-commands/account_quota_set", "account_quota_set", map[string]string{"user": name, "what": what, "limit": limit, "confirm": "no"})
	if errors.Is(err, errExists) { // (conflict, there too)
		return errKeepsMore
	}
	return err
}

// Tell writes to an account in chat.
func (s *Server) Tell(name, text string) error {
	return s.write(fmt.Sprintf("<message type='chat' id='%s' from='%s' to='%s'><body>%s</body></message>",
		randomText(12), esc(s.Name), esc(s.jid(name)), esc(text)))
}

func esc(s string) string {
	var b strings.Builder
	xml.EscapeText(&b, []byte(s))
	return b.String()
}

func randomText(bytes int) string {
	b := make([]byte, bytes)
	rand.Read(b) // never fails (crypto/rand)
	return hex.EncodeToString(b)
}
