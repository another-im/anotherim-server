// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"bufio"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"fmt"
	"log/slog"
	"math/big"
	"net"
	"strings"
	"testing"
	"time"
)

// RFC 7677's example.
func TestScram(t *testing.T) {
	last, server, err := scram(sha256.New, "pencil", "n=user,r=rOprNGfwEbeRWgbNEkqO",
		"r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096")
	if err != nil || last != "c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ=" ||
		server != "v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=" {
		t.Error(last, server, err)
	}
	if _, _, err := scram(sha256.New, "pencil", "n=user,r=abc", "r=other,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"); err == nil {
		t.Error("a challenge to another")
	}
}

// loginServer lets ann in with "right", and answers everybody else as told.
func loginServer(t *testing.T, failure string) *Server {
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	c := &x509.Certificate{SerialNumber: big.NewInt(1), NotAfter: time.Now().Add(time.Hour)}
	der, err := x509.CreateCertificate(rand.Reader, c, c, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	l, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}}})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	serve := func(c net.Conn) {
		defer c.Close()
		in := bufio.NewReader(c)
		text := func(end string) string {
			s := ""
			for !strings.HasSuffix(s, end) {
				b, err := in.ReadByte()
				if err != nil {
					return ""
				}
				s += string(b)
			}
			s = strings.TrimSuffix(s, end)
			b, _ := base64.StdEncoding.DecodeString(s[strings.LastIndex(s, ">")+1:])
			return string(b)
		}
		say := func(f string, a ...any) { fmt.Fprintf(c, f, a...) }
		text("version='1.0'>")
		say("<?xml version='1.0'?><stream:stream xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams' id='x'><stream:features><mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><mechanism>PLAIN</mechanism><mechanism>SCRAM-SHA-256</mechanism></mechanisms></stream:features>")
		bare := strings.TrimPrefix(text("</auth>"), "n,,")
		_, nonce, _ := strings.Cut(bare, ",r=")
		challenge := "r=" + nonce + "more,s=" + base64.StdEncoding.EncodeToString([]byte("salt")) + ",i=4096"
		say("<challenge xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>%s</challenge>", base64.StdEncoding.EncodeToString([]byte(challenge)))
		want, server, _ := scram(sha256.New, "right", bare, challenge)
		if text("</response>") == want && strings.HasPrefix(bare, "n=ann,") {
			say("<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>%s</success>", base64.StdEncoding.EncodeToString([]byte(server)))
		} else {
			say("<failure xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><%s/></failure>", failure)
		}
	}
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go serve(c)
		}
	}()
	return &Server{Login: l.Addr().String(), Domain: "test", Log: slog.New(slog.DiscardHandler)}
}

func TestOpens(t *testing.T) {
	s := loginServer(t, "not-authorized")
	if is, err := s.Opens(t.Context(), "ann", "right"); !is || err != nil {
		t.Error("the right password:", is, err)
	}
	if is, err := s.Opens(t.Context(), "ann", "wrong"); is || err != nil {
		t.Error("a wrong one:", is, err)
	}
	if is, err := loginServer(t, "account-disabled").Opens(t.Context(), "ann", "wrong"); is || err != nil {
		t.Error("one that is shut is not the one just made:", is, err)
	}
	if is, err := loginServer(t, "temporary-auth-failure").Opens(t.Context(), "ann", "wrong"); is || err == nil {
		t.Error("a server that cannot tell is no `no`:", is, err)
	}
	if _, err := (&Server{Login: "127.0.0.1:1"}).Opens(t.Context(), "ann", "right"); err == nil {
		t.Error("nor one that is away")
	}
}
