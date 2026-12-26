// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"context"
	"crypto/tls"
	"net/url"
	"time"

	"github.com/go-ldap/ldap/v3"
)

// LDAP is the directory our own Keycloak has its people from. It is asked
// here for one thing only, whether it answers (Desk.Round says why). Always
// over TLS with a certificate that is good: ldaps://, or ldap:// with
// StartTLS.
type LDAP struct{ URL, Base, Bind, Password string }

func (l *LDAP) Check(context.Context) error {
	u, err := url.Parse(l.URL)
	if err != nil {
		return err
	}
	conf := &tls.Config{ServerName: u.Hostname()}
	c, err := ldap.DialURL(l.URL, ldap.DialWithTLSConfig(conf))
	if err != nil {
		return err
	}
	defer c.Close()
	c.SetTimeout(10 * time.Second)
	if u.Scheme != "ldaps" {
		if err := c.StartTLS(conf); err != nil {
			return err
		}
	}
	if err := c.Bind(l.Bind, l.Password); err != nil {
		return err
	}
	_, err = c.Search(ldap.NewSearchRequest(l.Base, ldap.ScopeBaseObject, ldap.NeverDerefAliases, 1, 10, false, "(objectClass=*)", []string{"1.1"}, nil))
	return err
}
