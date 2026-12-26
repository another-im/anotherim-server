// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"bufio"
	"context"
	"crypto/sha1"
	"encoding/hex"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"regexp"
	"strings"
	"testing"
	"time"
)

// listener plays the component side of a server: the handshake, then an
// answer to each command, in the words of the three servers' sources.
func listener(t *testing.T, style string, seen chan<- string) string {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	go func() {
		c, err := l.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		in := bufio.NewReader(c)
		until := func(end string) string {
			var b strings.Builder
			for !strings.HasSuffix(b.String(), end) {
				x, err := in.ReadByte()
				if err != nil {
					return ""
				}
				b.WriteByte(x)
			}
			return b.String()
		}
		until("to='sso.test'>")
		fmt.Fprint(c, "<?xml version='1.0'?><stream:stream xmlns:stream='http://etherx.jabber.org/streams' xmlns='jabber:component:accept' id='77' from='sso.test'>")
		sum := sha1.Sum([]byte("77secret"))
		if until("</handshake>") != "<handshake>"+hex.EncodeToString(sum[:])+"</handshake>" {
			fmt.Fprint(c, "<stream:error><not-authorized xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error></stream:stream>")
			return
		}
		fmt.Fprint(c, "<handshake/><iq type='get' id='p1' from='test' to='sso.test'><ping xmlns='urn:xmpp:ping'/></iq>")
		attr := func(s, name string) string {
			m := regexp.MustCompile(name + `='([^']*)'`).FindStringSubmatch(s)
			if m == nil {
				return ""
			}
			return m[1]
		}
		for {
			q := until("</iq>")
			if q == "" {
				return
			}
			seen <- q
			if !strings.Contains(q, "<command") {
				continue
			}
			node, id := attr(q, "node"), attr(q, "id")
			reply := func(status, rest string) {
				fmt.Fprintf(c, "<iq type='result' id='%s' from='test' to='sso.test'><command xmlns='http://jabber.org/protocol/commands' node='%s' sessionid='s1' status='%s'>%s</command></iq>", id, node, status, rest)
			}
			if !strings.Contains(q, "sessionid=") {
				fields := "accountjids"
				switch {
				case strings.HasSuffix(node, "#add-user"):
					fields = "accountjid password password-verify"
				case strings.HasSuffix(node, "#change-user-password"):
					fields = "accountjid password"
				case strings.HasSuffix(node, "#end-user-session") && style == "ejabberd":
					fields = "accountjid"
				}
				x := ""
				for _, f := range strings.Fields("FORM_TYPE " + fields) {
					x += "<field var='" + f + "'/>"
				}
				reply("executing", "<actions execute='complete'><complete/></actions><x xmlns='jabber:x:data' type='form'>"+x+"</x>")
				continue
			}
			missing := strings.Contains(q, "nobody@test")
			switch {
			case strings.HasSuffix(node, "#add-user") && strings.Contains(q, "taken@test"):
				switch style {
				case "ejabberd":
					fmt.Fprintf(c, "<iq type='error' id='%s' from='test' to='sso.test'><error type='cancel'><conflict xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>", id)
				case "prosody":
					reply("completed", "<note type='error'>Account already exists</note>")
				case "openfire":
					reply("completed", "<note type='error'>User already exists.</note>")
				}
			case missing && style == "ejabberd":
				fmt.Fprintf(c, "<iq type='error' id='%s' from='test' to='sso.test'><error type='wait'><internal-server-error xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>", id)
			case missing && style == "prosody":
				reply("completed", "<note type='info'>The following accounts could not be disabled:\nnobody@test</note>")
			case missing:
				reply("completed", "<note type='error'>User does not exist</note>")
			case strings.HasSuffix(node, "#end-user-session") && style == "prosody":
				reply("completed", "<note type='info'>The following accounts could not be disconnected:\nann@test</note>")
			case style == "ejabberd":
				reply("completed", "")
			default:
				reply("completed", "<note type='info'>done</note>")
			}
		}
	}()
	return l.Addr().String()
}

func TestCommands(t *testing.T) {
	for _, style := range []string{"ejabberd", "prosody", "openfire"} {
		t.Run(style, func(t *testing.T) {
			seen := make(chan string, 100)
			up := make(chan bool, 1)
			s := &Server{Address: listener(t, style, seen), Name: "sso.test", Domain: "test", Secret: "secret", Log: slog.New(slog.DiscardHandler), OnUp: func() { up <- true }}
			ctx, stop := context.WithTimeout(t.Context(), 20*time.Second)
			defer stop()
			if err := s.Shut(ctx, "ann"); !errors.Is(err, errAway) {
				t.Fatal("not connected yet", err)
			}
			go s.Run(ctx)
			<-up
			if q := <-seen; !strings.Contains(q, "service-unavailable") || !strings.Contains(q, "id='p1'") {
				t.Error("the ping's answer:", q)
			}
			if err := s.Add(ctx, "ann", "p<w'"); err != nil {
				t.Error("add", err)
			}
			<-seen
			if q := <-seen; !strings.Contains(q, "<value>ann@test</value>") || strings.Count(q, "p&lt;w&#39;") != 2 || !strings.Contains(q, "sessionid='s1'") {
				t.Error("the form:", q)
			}
			if err := s.Add(ctx, "taken", "x"); !errors.Is(err, errExists) {
				t.Error("a name taken:", err)
			}
			for what, err := range map[string]error{"password": s.SetPassword(ctx, "ann", "x"), "shut": s.Shut(ctx, "ann"), "open": s.Open(ctx, "ann")} {
				if err != nil {
					t.Error(what, err)
				}
			}
			if err := s.Shut(ctx, "nobody"); err == nil || errors.Is(err, errAway) {
				t.Error("nobody was shut:", err)
			}
		})
	}
}

func TestWrongSecret(t *testing.T) {
	s := &Server{Address: listener(t, "", nil), Name: "sso.test", Domain: "test", Secret: "other", Log: slog.New(slog.DiscardHandler)}
	if err := s.session(t.Context()); err == nil || !strings.Contains(err.Error(), "handshake") {
		t.Error(err)
	}
}

// A server that is gone without a word: the connection is given up, and one
// that answers is kept.
func TestSilentServer(t *testing.T) {
	for _, c := range []struct{ answers, ended bool }{{false, true}, {true, false}} {
		l, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		defer l.Close()
		go func() {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			fmt.Fprint(conn, "<?xml version='1.0'?><stream:stream xmlns:stream='http://etherx.jabber.org/streams' xmlns='jabber:component:accept' id='77'><handshake/>")
			buf := make([]byte, 9999)
			for {
				n, err := conn.Read(buf)
				if err != nil {
					return
				}
				if c.answers && strings.Contains(string(buf[:n]), "urn:xmpp:ping") {
					fmt.Fprint(conn, "<iq type='error' id='ping' from='test' to='sso.test'><error type='cancel'/></iq>")
				}
			}
		}()
		s := &Server{Address: l.Addr().String(), Name: "sso.test", Domain: "test", Secret: "x", Log: slog.New(slog.DiscardHandler), pace: 100}
		ctx, stop := context.WithTimeout(t.Context(), 2*time.Second)
		s.session(ctx)
		if ended := ctx.Err() == nil; ended != c.ended {
			t.Errorf("answers %v: ended by itself %v", c.answers, ended)
		}
		stop()
	}
}

// Two nodes: the one we are connected to is not gone to again, the other is.
func TestEachNode(t *testing.T) {
	seen := make(chan string, 100)
	at := listener(t, "ejabberd", seen)
	s := &Server{Address: at, Nodes: true, Name: "sso.test", Domain: "test", Secret: "secret", Log: slog.New(slog.DiscardHandler)}
	if err := s.ShutEverywhere(t.Context(), []string{"ann", "bob"}); err != nil {
		t.Fatal(err)
	}
	close(seen)
	all := ""
	for q := range seen {
		all += q
	}
	for _, name := range []string{"ann", "bob"} {
		if !strings.Contains(all, "#disable-user") || strings.Count(all, name+"@test") != 2 { // shut, and out
			t.Error(name, all)
		}
	}
	if err := s.ShutEverywhere(t.Context(), []string{"ann"}); err == nil {
		t.Error("a node that does not answer is said")
	}
	a, b := net.Pipe()
	defer a.Close()
	s.conn = named{b, at}
	if err := s.ShutEverywhere(t.Context(), []string{"ann"}); err != nil {
		t.Error("gone to where we are:", err)
	}
}

// A node that does not know its own domain is left, whatever was asked, and
// whoever waits hears that the server is away; the next goes elsewhere.
func TestAstray(t *testing.T) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	go func() {
		conn, err := l.Accept()
		if err != nil {
			return
		}
		fmt.Fprint(conn, "<?xml version='1.0'?><stream:stream xmlns:stream='http://etherx.jabber.org/streams' xmlns='jabber:component:accept' id='77'><handshake/>")
		buf := make([]byte, 9999)
		for {
			n, err := conn.Read(buf)
			if err != nil {
				return
			}
			if m := regexp.MustCompile(`<iq type='set' id='([^']*)'`).FindSubmatch(buf[:n]); m != nil {
				fmt.Fprintf(conn, "<iq type='error' id='%s' from='test' to='sso.test'><error type='cancel'><remote-server-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>", m[1])
			}
		}
	}()
	s := &Server{Address: l.Addr().String(), Nodes: true, Name: "sso.test", Domain: "test", Secret: "x", Log: slog.New(slog.DiscardHandler)}
	shut := make(chan error, 1)
	s.OnUp = func() { shut <- s.Shut(t.Context(), "ann") }
	ctx, stop := context.WithTimeout(t.Context(), 5*time.Second)
	defer stop()
	s.session(ctx)
	if ctx.Err() != nil {
		t.Error("it stays there")
	}
	if err := <-shut; !errors.Is(err, errAway) {
		t.Error(err)
	}
	if s.last != "127.0.0.1" {
		t.Error("the next goes there first again:", s.last)
	}
	for _, c := range [][3]string{{"a b c", "a", "b c a"}, {"a b c", "", "a b c"}, {"a b c", "x", "a b c"}, {"a", "a", "a"}} {
		if got := strings.Join(lastOf(strings.Fields(c[0]), c[1]), " "); got != c[2] {
			t.Error(c, got)
		}
	}
}

type named struct {
	net.Conn
	at string
}

func (n named) RemoteAddr() net.Addr { a, _ := net.ResolveTCPAddr("tcp", n.at); return a }
