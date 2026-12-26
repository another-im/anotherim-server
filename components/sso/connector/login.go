// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/pbkdf2"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/tls"
	"encoding/base64"
	"encoding/xml"
	"errors"
	"fmt"
	"hash"
	"net"
	"slices"
	"strconv"
	"strings"
	"time"
)

// Opens says whether the account has this password, by a login as any client
// does it (SCRAM, RFC 5802; direct TLS). It is asked for one reason: whether
// an account that is there after an adding with no answer is the one we made.
// The certificate is not looked at: the way is the deployment's own network,
// it may be self-signed, and SCRAM gives the password to nobody.
func (s *Server) Opens(ctx context.Context, name, password string) (bool, error) {
	ctx, cancel := context.WithTimeout(ctx, answerIn)
	defer cancel()
	d := tls.Dialer{NetDialer: &net.Dialer{}, Config: &tls.Config{ServerName: s.Domain, InsecureSkipVerify: true}}
	c, err := d.DialContext(ctx, "tcp", s.Login)
	if err != nil {
		return false, err
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(answerIn))
	if _, err := fmt.Fprintf(c, "<?xml version='1.0'?><stream:stream xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams' to='%s' version='1.0'>", esc(s.Domain)); err != nil {
		return false, err
	}
	dec := xml.NewDecoder(c)
	if start, err := nextStart(dec); err != nil || start.Name.Local != "stream" {
		return false, fmt.Errorf("no stream was answered: %w", errors.Join(err, errAway))
	}
	var offer struct {
		XMLName xml.Name
		SASL    []string `xml:"urn:ietf:params:xml:ns:xmpp-sasl mechanisms>mechanism"`
	}
	if err := next(dec, &offer); err != nil {
		return false, err
	}
	mech, h := "SCRAM-SHA-256", sha256.New
	if !slices.Contains(offer.SASL, mech) {
		if mech, h = "SCRAM-SHA-1", sha1.New; !slices.Contains(offer.SASL, mech) {
			return false, errors.New("the server offers no SCRAM")
		}
	}
	bare := "n=" + name + ",r=" + randomText(12) // (a good name has no , or =)
	say := func(element, text string) (*saslAnswer, error) {
		if _, err := fmt.Fprintf(c, "<%s xmlns='urn:ietf:params:xml:ns:xmpp-sasl'%s>%s</%[1]s>", element,
			map[string]string{"auth": " mechanism='" + mech + "'"}[element], base64.StdEncoding.EncodeToString([]byte(text))); err != nil {
			return nil, err
		}
		a := new(saslAnswer)
		return a, next(dec, a)
	}
	a, err := say("auth", "n,,"+bare)
	if err != nil || a.XMLName.Local != "challenge" {
		return a.no(err)
	}
	challenge, err := base64.StdEncoding.DecodeString(strings.TrimSpace(a.Text))
	if err != nil {
		return false, err
	}
	final, server, err := scram(h, password, bare, string(challenge))
	if err != nil {
		return false, err
	}
	if a, err = say("response", final); err != nil || a.XMLName.Local != "success" {
		return a.no(err)
	}
	if got, _ := base64.StdEncoding.DecodeString(strings.TrimSpace(a.Text)); !bytes.Equal(got, []byte(server)) {
		return false, errors.New("the server did not show that it knows the password")
	}
	return true, nil
}

type saslAnswer struct {
	XMLName xml.Name
	Text    string `xml:",chardata"`
	Parts   []struct {
		XMLName xml.Name
	} `xml:",any"`
}

// no: the server's word that the password is wrong is a no, and so is that the
// account is shut, for one that we had just made is not. Anything else says
// nothing.
func (a *saslAnswer) no(err error) (bool, error) {
	if err != nil {
		return false, err
	}
	why := ""
	if len(a.Parts) > 0 {
		why = a.Parts[0].XMLName.Local
	}
	if a.XMLName.Local == "failure" && (why == "not-authorized" || why == "account-disabled") {
		return false, nil
	}
	return false, fmt.Errorf("the login was answered with %s %s", a.XMLName.Local, why)
}

func next(dec *xml.Decoder, into any) error {
	start, err := nextStart(dec)
	if err != nil {
		return err
	}
	return dec.DecodeElement(into, &start)
}

// scram gives the client's last message and the server's, which it must answer.
func scram(h func() hash.Hash, password, bare, challenge string) (final, server string, err error) {
	at := map[string]string{}
	for _, w := range strings.Split(challenge, ",") {
		k, v, _ := strings.Cut(w, "=")
		at[k] = v
	}
	_, ours, _ := strings.Cut(bare, ",r=")
	salt, err := base64.StdEncoding.DecodeString(at["s"])
	rounds, e := strconv.Atoi(at["i"])
	if err != nil || e != nil || rounds < 1 || rounds > 10_000_000 || !strings.HasPrefix(at["r"], ours) {
		return "", "", errors.New("the server's challenge is not SCRAM's")
	}
	mac := func(key []byte, text string) []byte {
		m := hmac.New(h, key)
		m.Write([]byte(text))
		return m.Sum(nil)
	}
	salted, err := pbkdf2.Key(h, password, salt, rounds, h().Size())
	if err != nil {
		return "", "", err
	}
	key := mac(salted, "Client Key")
	stored := h()
	stored.Write(key)
	last := "c=biws,r=" + at["r"]
	all := bare + "," + challenge + "," + last
	for i, b := range mac(stored.Sum(nil), all) {
		key[i] ^= b
	}
	return last + ",p=" + base64.StdEncoding.EncodeToString(key),
		"v=" + base64.StdEncoding.EncodeToString(mac(mac(salted, "Server Key"), all)), nil
}
