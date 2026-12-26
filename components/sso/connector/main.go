// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

// Command sso ties the people of an identity provider (OpenID Connect) to
// accounts on the XMPP server beside it: ejabberd, Prosody or Openfire.
// Whoever signs in on its page gets an account and one password for chat,
// mail and the disk, which all ask that server; whom the provider lets go,
// their account is shut. docs/sso.md is the operator's page, and
// components/sso/env.sh says which settings are written for it.
//
//	sso          the connector
//	sso ctl ...  the operator's commands, in the same container (ctl.sh)
package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"sync"
	"syscall"
	"time"
)

const (
	socket = "/run/sso/ctl"
	store  = "/var/lib/sso"
)

func main() {
	log := slog.New(slog.NewTextHandler(os.Stderr, nil))
	var err error
	if len(os.Args) > 1 && os.Args[1] == "ctl" {
		err = ctl(socket, os.Args[2:], os.Stdout)
	} else {
		err = run(log)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "sso:", strings.TrimSpace(err.Error()))
		os.Exit(1)
	}
}

func or(name, other string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return other
}

func run(log *slog.Logger) error {
	var missing []string
	need := func(name string) string {
		v := os.Getenv(name)
		if v == "" {
			missing = append(missing, name)
		}
		return v
	}
	domain, own := need("SSO_DOMAIN"), strings.TrimSuffix(need("SSO_URL"), "/")
	master := need("SSO_KEY")
	server := &Server{Address: need("SSO_SERVER"), Name: "sso." + domain, Domain: domain, Secret: need("COMPONENT_SECRET"), Log: log}
	if host, _, err := net.SplitHostPort(server.Address); err == nil {
		server.Login = net.JoinHostPort(host, "5223")
		server.Nodes = host == "nodes" // (make env, in a cluster)
	}
	nameFrom := or("OIDC_NAME", "preferred_username")
	provider := &Provider{Issuer: need("OIDC_ISSUER"), Discovery: os.Getenv("OIDC_DISCOVERY"), ClientID: need("OIDC_CLIENT_ID"),
		Secret: need("OIDC_CLIENT_SECRET"), Redirect: own + "/back"}
	var directory Directory
	if at := os.Getenv("LDAP_URL"); at != "" {
		directory = &LDAP{URL: at, Base: need("LDAP_BASE"), Bind: need("LDAP_BIND"), Password: need("LDAP_SECRET")}
	}
	if len(missing) > 0 {
		return errors.New("not in the environment: " + strings.Join(missing, ", "))
	}
	every, err := time.ParseDuration(or("SSO_CHECK_EVERY", "5m"))
	if err != nil || every < time.Second {
		return errors.New("SSO_CHECK_EVERY is a time such as 5m")
	}
	silent, err := time.ParseDuration(or("SSO_SILENT_FOR", "24h"))
	if err != nil {
		return errors.New("SSO_SILENT_FOR is a time such as 24h")
	}
	keys, err := NewKeys(master)
	if err != nil {
		return fmt.Errorf("SSO_KEY: %w", err)
	}
	var old *Keys
	if v := os.Getenv("SSO_KEY_OLD"); v != "" {
		if old, err = NewKeys(v); err != nil {
			return fmt.Errorf("SSO_KEY_OLD: %w", err)
		}
	}
	allow, err := ParseRule(os.Getenv("OIDC_ALLOW"))
	if err != nil {
		return fmt.Errorf("OIDC_ALLOW: %w", err)
	}
	provider.Email = nameFrom == "email" || allow.email()
	if provider.Issuer == google && len(allow) == 0 {
		return errors.New("with Google OIDC_ALLOW is needed, such as hd=example.com: everybody has an account there")
	}
	reserved := map[string]bool{}
	for _, n := range strings.Fields(os.Getenv("SSO_RESERVED")) {
		reserved[n] = true
	}
	people, err := OpenPeople(store + "/people")
	if err != nil {
		return err
	}
	desk := &Desk{Domain: domain, Issuer: provider.Issuer, NameFrom: nameFrom, Allow: allow, Reserved: reserved, Keys: keys, Old: old,
		People: people, Accounts: server, Provider: provider, Directory: directory, Silent: silent, Limits: os.Getenv("OIDC_QUOTA") == "1", Disk: os.Getenv("SSO_DISK") != "", Log: log}
	web := &Web{Desk: desk, Provider: provider, Keys: keys, Domain: domain, Mail: os.Getenv("SSO_MAIL"),
		Disk: strings.TrimSuffix(os.Getenv("SSO_DISK"), "/"), DiskAuth: os.Getenv("SSO_DISK_TOKEN"), MailAuth: os.Getenv("SSO_MAIL_TOKEN"), Log: log}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()
	server.OnUp = func() { desk.Settle(ctx, true) }
	var one sync.Mutex // one round at a time, the operator's too
	round := func(believe bool) {
		one.Lock()
		defer one.Unlock()
		desk.Round(ctx, believe)
	}

	fail := make(chan error, 3)
	var all []*http.Server
	serve := func(l net.Listener, err error, h http.Handler, answer time.Duration) error {
		if err != nil {
			return err
		}
		s := &http.Server{Handler: h, ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 20 * time.Second,
			WriteTimeout: answer, IdleTimeout: time.Minute, MaxHeaderBytes: 32 << 10,
			ErrorLog: slog.NewLogLogger(log.Handler(), slog.LevelWarn)}
		all = append(all, s)
		go func() { fail <- s.Serve(l) }()
		return nil
	}
	l, err := net.Listen("tcp", ":8080")
	if err := serve(l, err, web.Handler(), 2*time.Minute); err != nil {
		return err
	}
	l, err = net.Listen("tcp", ":8081")
	if err := serve(l, err, web.Inner(), 20*time.Second); err != nil {
		return err
	}
	l, err = listenSocket(socket)
	if err := serve(l, err, desk.ctlHandler(server.Up, round), 0); err != nil {
		return err
	}
	go server.Run(ctx)
	go func() {
		t := time.NewTicker(every)
		defer t.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
				round(false)
			}
		}
	}()
	log.Info("started", "domain", domain, "provider", provider.Issuer, "people", len(people.All()))
	select {
	case err = <-fail:
	case <-ctx.Done():
		err = nil
	}
	end, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	for _, s := range all {
		s.Shutdown(end)
	}
	return err
}
