// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"encoding/json"
	"errors"
	"log/slog"
	"maps"
	"net/http"
	"net/http/httptest"
	"net/url"
	"sync"
	"testing"
	"time"

	"github.com/go-jose/go-jose/v4"
	"github.com/go-jose/go-jose/v4/jwt"
	"golang.org/x/oauth2"
)

// stand is a provider of OpenID Connect that says what a test wants.
type stand struct {
	*httptest.Server
	key    *rsa.PrivateKey
	mu     sync.Mutex
	codes  map[string]url.Values // what the browser asked with, by code; good once
	person map[string]any        // who signs in
	change func(claims map[string]any)
	sign   *rsa.PrivateKey  // another key than the published one
	gone   map[string]bool  // subjects refused at the token endpoint
	broken bool             // answers 500 there
	asked  func(sub string) // told of each refresh
	odd    map[string]bool  // subjects about whom it answers 500 invalid_request, as Dex does
	noID   bool             // no ID token at a refresh
	authed time.Time        // when they signed in there; zero: it does not say
	query  url.Values       // what the browser last came with
}

func newStand(t *testing.T) *stand {
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	s := &stand{key: key, sign: key, codes: map[string]url.Values{}, gone: map[string]bool{}}
	s.person = map[string]any{"sub": "u-1", "preferred_username": "Ann"}
	mux := http.NewServeMux()
	mux.HandleFunc("/.well-known/openid-configuration", func(w http.ResponseWriter, _ *http.Request) {
		json.NewEncoder(w).Encode(map[string]any{"issuer": s.URL, "authorization_endpoint": s.URL + "/auth", "token_endpoint": s.URL + "/token",
			"jwks_uri": s.URL + "/keys", "userinfo_endpoint": s.URL + "/me", "id_token_signing_alg_values_supported": []string{"RS256"}})
	})
	mux.HandleFunc("/keys", func(w http.ResponseWriter, _ *http.Request) {
		json.NewEncoder(w).Encode(jose.JSONWebKeySet{Keys: []jose.JSONWebKey{{Key: &key.PublicKey, KeyID: "k", Algorithm: "RS256", Use: "sig"}}})
	})
	mux.HandleFunc("/me", func(w http.ResponseWriter, _ *http.Request) {
		s.mu.Lock()
		defer s.mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(s.person)
	})
	mux.HandleFunc("/token", s.token)
	s.Server = httptest.NewServer(mux)
	t.Cleanup(s.Close)
	return s
}

func (s *stand) token(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	no := func(code int, what string) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(code)
		json.NewEncoder(w).Encode(map[string]string{"error": what})
	}
	id, secret, _ := r.BasicAuth()
	if s.broken {
		no(500, "server_error")
		return
	}
	if id != "chat" || secret != "s3cret" {
		no(401, "invalid_client")
		return
	}
	sub := s.person["sub"].(string)
	claims := maps.Clone(s.person)
	switch r.PostFormValue("grant_type") {
	case "authorization_code":
		q, ok := s.codes[r.PostFormValue("code")]
		delete(s.codes, r.PostFormValue("code"))
		if !ok || oauth2.S256ChallengeFromVerifier(r.PostFormValue("code_verifier")) != q.Get("code_challenge") {
			no(400, "invalid_grant")
			return
		}
		claims["nonce"], s.query = q.Get("nonce"), q
		if !s.authed.IsZero() {
			claims["auth_time"] = s.authed.Unix()
		}
	case "refresh_token":
		sub = r.PostFormValue("refresh_token")[len("r-"):]
		if s.asked != nil {
			s.asked(sub)
		}
		if s.odd[sub] {
			no(500, "invalid_request")
			return
		}
		if s.gone[sub] {
			no(400, "invalid_grant")
			return
		}
		claims["sub"] = sub
	}
	claims["iss"], claims["aud"], claims["exp"] = s.URL, "chat", time.Now().Add(time.Hour).Unix()
	if s.change != nil {
		s.change(claims)
	}
	sig, _ := jose.NewSigner(jose.SigningKey{Algorithm: jose.RS256, Key: jose.JSONWebKey{Key: s.sign, KeyID: "k"}}, nil)
	raw, _ := jwt.Signed(sig).Claims(claims).Serialize()
	out := map[string]any{"access_token": "a", "token_type": "Bearer", "refresh_token": "r-" + sub, "id_token": raw}
	if s.noID && r.PostFormValue("grant_type") == "refresh_token" {
		delete(out, "id_token")
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(out)
}

// accounts is the XMPP server.
type accounts struct {
	mu       sync.Mutex
	password map[string]string
	shut     map[string]bool
	told     []string
	limit    map[string]string // by "ann files"
	keeps    map[string]bool   // more messages than any limit
	limited  int               // how often one was given
	did      []string          // the order: "shut ann", "limit ann"
	every    [][]string        // those shut at every node
	away     bool
	mute     bool          // does what it is told, and the answer is lost
	slow     chan struct{} // an adding waits for it, or for the asker to give up
}

func (a *accounts) on(name string, do func() error) error {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.away {
		return errAway
	}
	if _, ok := a.password[name]; !ok {
		return refused{"no such account " + name}
	}
	return do()
}
func (a *accounts) Add(ctx context.Context, name, password string) error {
	if a.slow != nil {
		select {
		case <-a.slow:
		case <-ctx.Done():
			a.add(name, password) // (it was told already)
			return errAway
		}
	}
	err := a.add(name, password)
	if a.mute {
		return errAway
	}
	return err
}
func (a *accounts) add(name, password string) error {
	err := a.on(name, func() error { return errExists })
	if errors.As(err, new(refused)) {
		a.mu.Lock()
		defer a.mu.Unlock()
		a.password[name] = password
		return nil
	}
	return err
}
func (a *accounts) SetPassword(_ context.Context, name, password string) error {
	return a.on(name, func() error { a.password[name] = password; return nil })
}
func (a *accounts) Shut(_ context.Context, name string) error {
	return a.on(name, func() error { a.shut[name] = true; a.did = append(a.did, "shut "+name); return nil })
}
func (a *accounts) Open(_ context.Context, name string) error {
	return a.on(name, func() error { delete(a.shut, name); return nil })
}
func (a *accounts) Opens(_ context.Context, name, password string) (is bool, err error) {
	if err = a.on(name, func() error { is = a.password[name] == password && !a.shut[name]; return nil }); errors.As(err, new(refused)) {
		err = nil
	}
	return is, err
}
func (a *accounts) Limit(_ context.Context, name, what, limit string) error {
	return a.on(name, func() error {
		a.limited++
		a.did = append(a.did, "limit "+name)
		if what == "messages" && a.keeps[name] {
			return errKeepsMore
		}
		a.limit[name+" "+what] = limit
		return nil
	})
}
func (a *accounts) ShutEverywhere(_ context.Context, names []string) error {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.every = append(a.every, names)
	return nil
}
func (a *accounts) Tell(name, text string) error {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.told = append(a.told, text)
	return nil
}

type rig struct {
	*testing.T
	stand *stand
	acc   *accounts
	desk  *Desk
	web   *Web
	dir   string
}

const testKey = "0123456789abcdef0123456789abcdef"

func newRig(t *testing.T) *rig {
	r := &rig{T: t, stand: newStand(t), dir: t.TempDir(), acc: &accounts{password: map[string]string{}, shut: map[string]bool{}, limit: map[string]string{}, keeps: map[string]bool{}}}
	r.start(testKey, "")
	return r
}

// start makes the connector as main does, from what is on the disk.
func (r *rig) start(key, old string) {
	r.Helper()
	people, err := OpenPeople(r.dir)
	if err != nil {
		r.Fatal(err)
	}
	keys, err := NewKeys(key)
	if err != nil {
		r.Fatal(err)
	}
	p := &Provider{Issuer: r.stand.URL, ClientID: "chat", Secret: "s3cret", Redirect: "https://sso.test/back"}
	log := slog.New(slog.DiscardHandler)
	r.desk = &Desk{Domain: "test", Issuer: p.Issuer, NameFrom: "preferred_username", Reserved: map[string]bool{"admin": true}, Keys: keys,
		People: people, Accounts: r.acc, Provider: p, Silent: 24 * time.Hour, Limits: true, Log: log}
	if old != "" {
		r.desk.Old, _ = NewKeys(old)
	}
	r.web = &Web{Desk: r.desk, Provider: p, Keys: keys, Domain: "test", Disk: "https://cloud.test", DiskAuth: "tok", MailAuth: "mail-tok", Log: log}
}

func (r *rig) must(what string, ok bool) {
	r.Helper()
	if !ok {
		r.Fatal("not so: " + what)
	}
}

func contextWithCancel(req *http.Request) (*http.Request, func()) {
	ctx, cancel := context.WithCancel(req.Context())
	return req.WithContext(ctx), cancel
}

func decode(t *testing.T, b []byte) (m map[string]any) {
	t.Helper()
	if err := json.Unmarshal(b, &m); err != nil {
		t.Fatal(err)
	}
	return
}
