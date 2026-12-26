// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/coreos/go-oidc/v3/oidc"
	"golang.org/x/oauth2"
)

const google = "https://accounts.google.com"

// Provider is the identity provider, by OpenID Connect. It is asked for its
// settings when it is first needed, so it may be away when this starts.
type Provider struct {
	Issuer    string
	Discovery string // where its settings are read, when not at the issuer's address: our own Keycloak, over the inner network
	ClientID  string
	Secret    string
	Redirect  string
	Email     bool // the e-mail address is asked for

	mu       sync.Mutex
	provider *oidc.Provider
	conf     *oauth2.Config
}

// errGone: the provider said that it knows this person no more. Whatever
// else goes wrong is not that.
var errGone = errors.New("the provider refuses this person")

// Identity is one sign-in at the provider.
type Identity struct {
	Issuer, Subject string
	Claims          map[string]any
	Refresh         string
}

// signedIn is when the person did so at the provider (auth_time), zero when
// it does not say.
func (id *Identity) signedIn() time.Time {
	if at, ok := id.Claims["auth_time"].(float64); ok {
		return time.Unix(int64(at), 0)
	}
	return time.Time{}
}

var httpClient = &http.Client{Timeout: 15 * time.Second}

func (p *Provider) ready() (*oidc.Provider, *oauth2.Config, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.provider != nil {
		return p.provider, p.conf, nil
	}
	// kept by the library for fetching keys later: not a request's context
	ctx := oidc.ClientContext(context.Background(), httpClient)
	at := p.Issuer
	if p.Discovery != "" {
		// the issuer it names must still be Issuer
		ctx, at = oidc.InsecureIssuerURLContext(ctx, p.Issuer), p.Discovery
	}
	o, err := oidc.NewProvider(ctx, at)
	if err != nil {
		return nil, nil, err
	}
	var more struct {
		Auth []string `json:"token_endpoint_auth_methods_supported"`
	}
	if err := o.Claims(&more); err != nil {
		return nil, nil, err
	}
	end := o.Endpoint()
	end.AuthStyle = oauth2.AuthStyleInHeader // the standard's default
	if len(more.Auth) > 0 && !slices.Contains(more.Auth, "client_secret_basic") {
		end.AuthStyle = oauth2.AuthStyleInParams
	}
	scopes := []string{oidc.ScopeOpenID, "profile"}
	if p.Email {
		scopes = append(scopes, "email")
	}
	if p.Issuer != google { // which has a parameter of its own for it
		scopes = append(scopes, oidc.ScopeOfflineAccess)
	}
	p.provider = o
	p.conf = &oauth2.Config{ClientID: p.ClientID, ClientSecret: p.Secret, Endpoint: end, RedirectURL: p.Redirect, Scopes: scopes}
	return p.provider, p.conf, nil
}

// freshFor is how old a sign-in at the provider may be to be shown the
// password that lasts: not whoever sits down at an open browser.
const freshFor = 5 * time.Minute

// SignIn is the address the browser is sent to. Fresh: the person must have
// signed in there within freshFor; login: they must do it now.
func (p *Provider) SignIn(state, nonce, verifier string, fresh, login bool) (string, error) {
	_, conf, err := p.ready()
	if err != nil {
		return "", err
	}
	opts := []oauth2.AuthCodeOption{oidc.Nonce(nonce), oauth2.S256ChallengeOption(verifier)}
	if p.Issuer == google {
		opts = append(opts, oauth2.AccessTypeOffline, oauth2.SetAuthURLParam("prompt", "consent"))
	}
	if fresh {
		opts = append(opts, oauth2.SetAuthURLParam("max_age", fmt.Sprint(int(freshFor.Seconds()))))
	}
	if login && p.Issuer != google {
		opts = append(opts, oauth2.SetAuthURLParam("prompt", "login"))
	}
	return conf.AuthCodeURL(state, opts...), nil
}

// Redeem turns the code the browser brought back into who it is.
func (p *Provider) Redeem(ctx context.Context, code, nonce, verifier string) (*Identity, error) {
	_, conf, err := p.ready()
	if err != nil {
		return nil, err
	}
	t, err := conf.Exchange(oidc.ClientContext(ctx, httpClient), code, oauth2.VerifierOption(verifier))
	if err != nil {
		return nil, tokenError(err)
	}
	raw, _ := t.Extra("id_token").(string)
	if raw == "" {
		return nil, errors.New("the provider gave no ID token")
	}
	tok, claims, err := p.verify(ctx, raw)
	if err != nil {
		return nil, err
	}
	if tok.Nonce == "" || tok.Nonce != nonce {
		return nil, errors.New("the ID token is of another sign-in (nonce)")
	}
	return &Identity{Issuer: tok.Issuer, Subject: tok.Subject, Claims: claims, Refresh: t.RefreshToken}, nil
}

// verify checks signature, issuer, audience and expiry, and that the token
// was made for this client when it names several.
func (p *Provider) verify(ctx context.Context, raw string) (*oidc.IDToken, map[string]any, error) {
	o, _, err := p.ready()
	if err != nil {
		return nil, nil, err
	}
	tok, err := o.VerifierContext(oidc.ClientContext(ctx, httpClient), &oidc.Config{ClientID: p.ClientID}).Verify(ctx, raw)
	if err != nil {
		return nil, nil, err
	}
	claims := map[string]any{}
	if err := tok.Claims(&claims); err != nil {
		return nil, nil, err
	}
	azp, has := claims["azp"].(string)
	if has && azp != p.ClientID || !has && len(tok.Audience) > 1 {
		return nil, nil, errors.New("the ID token was made for another client (azp)")
	}
	if tok.Subject == "" {
		return nil, nil, errors.New("the ID token names nobody")
	}
	return tok, claims, nil
}

// Ask uses a person's refresh token: errGone when the provider refuses it.
// The identity has the new refresh token, or the old one when none came.
func (p *Provider) Ask(ctx context.Context, subject, refresh string) (*Identity, error) {
	o, conf, err := p.ready()
	if err != nil {
		return nil, err
	}
	ctx = oidc.ClientContext(ctx, httpClient)
	t, err := conf.TokenSource(ctx, &oauth2.Token{RefreshToken: refresh}).Token()
	if err != nil {
		return nil, tokenError(err)
	}
	id := &Identity{Issuer: p.Issuer, Subject: subject, Refresh: t.RefreshToken}
	if id.Refresh == "" {
		id.Refresh = refresh
	}
	got := ""
	if raw, _ := t.Extra("id_token").(string); raw != "" {
		tok, claims, err := p.verify(ctx, raw)
		if err != nil {
			return id, err
		}
		got, id.Claims = tok.Subject, claims
	} else {
		info, err := o.UserInfo(ctx, oauth2.StaticTokenSource(t))
		if err != nil {
			return id, err
		}
		if err := info.Claims(&id.Claims); err != nil {
			return id, err
		}
		got = info.Subject
	}
	if got != subject {
		return id, errors.New("the provider answered with another person")
	}
	return id, nil
}

// tokenError leaves the provider's answer out of what is logged, but for
// its error code, and knows the one that says no.
func tokenError(err error) error {
	var r *oauth2.RetrieveError
	if !errors.As(err, &r) {
		return err
	}
	if r.ErrorCode == "invalid_grant" {
		return errGone
	}
	return fmt.Errorf("the provider's token endpoint answered %d %q", r.Response.StatusCode, r.ErrorCode)
}

// Rule is OIDC_ALLOW: claim=value, several with commas, one of which must
// hold; empty lets in everybody the provider lets in.
type Rule []struct{ claim, value string }

func ParseRule(s string) (Rule, error) {
	var r Rule
	for _, w := range strings.Split(s, ",") {
		if w = strings.TrimSpace(w); w == "" {
			continue
		}
		c, v, ok := strings.Cut(w, "=")
		if !ok || c == "" || v == "" {
			return nil, fmt.Errorf("%q is not claim=value", w)
		}
		r = append(r, struct{ claim, value string }{c, v})
	}
	return r, nil
}

// Allows looks at a claim that is a word or a list of words; a dot in its
// name goes into an object (realm_access.roles).
func (r Rule) Allows(claims map[string]any) bool {
	for _, w := range r {
		if w.claim == "email" && !verified(claims) {
			continue
		}
		switch v := claim(claims, w.claim).(type) {
		case string:
			if v == w.value {
				return true
			}
		case []any:
			if slices.Contains(v, any(w.value)) {
				return true
			}
		}
	}
	return len(r) == 0
}

// email: whether the rule goes by the e-mail address.
func (r Rule) email() bool {
	return slices.ContainsFunc(r, func(w struct{ claim, value string }) bool { return w.claim == "email" })
}

// verified: an e-mail address counts only where the provider says that it is
// this person's. Elsewhere anybody may write anybody's into their account.
func verified(claims map[string]any) bool {
	v := claims["email_verified"]
	return v == true || v == "true" // (some say it as a word)
}

func claim(claims map[string]any, name string) any {
	if v, ok := claims[name]; ok { // also a name with dots of its own
		return v
	}
	head, rest, ok := strings.Cut(name, ".")
	if !ok {
		return nil
	}
	in, _ := claims[head].(map[string]any)
	return claim(in, rest)
}
