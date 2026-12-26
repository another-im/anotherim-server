// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"maps"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"text/tabwriter"
	"time"

	"fmt"
)

// The operator's commands (ctl.sh) go over a socket in the container, which
// nobody else can reach, to the one process that keeps the people.

type status struct {
	XMPP     bool      `json:"xmpp"`      // the component is connected
	Trouble  string    `json:"trouble"`   // of the last round; empty: none
	LastGood time.Time `json:"last_good"` // the last round the provider answered in
	People   int       `json:"people"`
	Shut     int       `json:"shut"`
	Before   int       `json:"before"`  // how many are still those of the provider before, whom nobody is asked about
	Making   int       `json:"making"`  // for how many nobody knows yet whether the account was made
	Unasked  int       `json:"unasked"` // linked or opened by the operator, not come since: nobody asks whether they have left
	Limits   string    `json:"limits"`  // whose limits the provider says and the server has not
	OldKey   int       `json:"old_key"` // how many still have a password of the key before
}

// listed is a person as `list` has them.
type listed struct {
	Person
	Before bool `json:"before,omitempty"`  // of another provider than the present one
	OldKey bool `json:"old_key,omitempty"` // with a password of the key before
}

func (d *Desk) status(up bool) status {
	d.mu.Lock()
	s := status{XMPP: up, Trouble: d.trouble, LastGood: d.lastGood}
	d.mu.Unlock()
	for _, p := range d.People.Making() {
		s.Making++
		if p.Key != d.Keys.ID { // (the account may be there, with that password)
			s.OldKey++
		}
	}
	var limits []string
	for _, p := range d.People.All() {
		s.People++
		if p.Shut != "" {
			s.Shut++
		}
		if p.Issuer != d.Issuer {
			s.Before++
		}
		for _, what := range limited {
			if l := p.Limits[what]; l.Why != "" {
				limits = append(limits, p.Name+", "+what+": "+l.Why)
			}
		}
		if p.Linked {
			s.Unasked++
		}
		if p.Key != d.Keys.ID {
			s.OldKey++
		}
	}
	s.Limits = strings.Join(limits, "; ")
	return s
}

func (d *Desk) byName(name string, do func(p *Person) error) error {
	p := d.People.ByName(name)
	if p != nil {
		defer d.People.Lock(p.key())()
		p = d.People.Get(p.key())
	}
	if p == nil {
		return errors.New("no person has the account " + name)
	}
	return do(p)
}

// Operate does one of the operator's commands.
func (d *Desk) Operate(ctx context.Context, cmd, name, subject string) error {
	switch cmd {
	case "off":
		err := d.byName(name, func(p *Person) error { return d.shut(ctx, p, byOperator, "the operator's word") })
		if err == nil {
			d.everywhere(ctx)
		}
		return err
	case "on":
		return d.byName(name, func(p *Person) error {
			if err := d.Accounts.Open(ctx, p.Name); err != nil {
				return err
			}
			p.Shut, p.Why, p.Told = "", "", false
			if p.doubt() {
				// the token kept is the one refused: asked by it, the account would be shut again before anybody could come
				p.Refused, p.Refresh, p.Linked = time.Time{}, "", true
			}
			d.Log.Info("opened by the operator", "account", p.Name)
			return d.People.Put(p)
		})
	case "forget":
		return d.byName(name, func(p *Person) error {
			d.Log.Info("the operator parted the account from its person", "account", p.Name, "subject", p.Subject)
			return d.People.Remove(p)
		})
	case "link":
		if !goodName.MatchString(name) || subject == "" {
			return errors.New("link NAME IDENTIFIER: an account that exists, and the identifier the person was shown")
		}
		key := personKey(d.Issuer, subject)
		defer d.People.Lock(key)()
		if p := d.People.Get(key); p != nil && !p.Making {
			return errors.New("this person has the account " + p.Name + ": forget it first")
		}
		// the password is another from now on: whoever had the account before is out
		p := newPerson(d.Issuer, subject, name, nil)
		p.Linked, p.Handed = true, true
		if err := d.setPassword(ctx, p); errors.Is(err, errTaken) {
			return errors.New(name + " belongs to another person: forget it first")
		} else if err != nil {
			if e := d.People.Remove(p); e != nil {
				err = errors.Join(err, e)
			}
			return fmt.Errorf("nobody was linked, for the account %s could not be given another password: %w", name, err)
		}
		d.Log.Info("linked by the operator: the account has another password, and is opened when the person signs in", "account", name, "subject", subject)
		return nil
	}
	return errors.New("no such command: " + cmd)
}

// ctlHandler answers on the socket.
func (d *Desk) ctlHandler(up func() bool, round func(believe bool)) http.Handler {
	mux := http.NewServeMux()
	answer := func(w http.ResponseWriter, v any) { json.NewEncoder(w).Encode(v) }
	mux.HandleFunc("GET /status", func(w http.ResponseWriter, _ *http.Request) { answer(w, d.status(up())) })
	mux.HandleFunc("GET /list", func(w http.ResponseWriter, _ *http.Request) {
		all := d.People.All()
		for _, p := range all {
			p.Refresh = "" // sealed, and nobody's business
		}
		list := []listed{}
		for _, p := range all {
			list = append(list, listed{*p, p.Issuer != d.Issuer, p.Key != d.Keys.ID})
		}
		answer(w, list)
	})
	// what quota.sh asks before it changes a limit
	mux.HandleFunc("GET /limits", func(w http.ResponseWriter, r *http.Request) {
		said := map[string]string{}
		if p := d.People.ByName(r.FormValue("name")); p != nil && p.Issuer == d.Issuer {
			d.mu.Lock() // (perhaps the operator sets it now: looked at again at the next round)
			maps.DeleteFunc(d.tried, func(k string, _ time.Time) bool { return strings.HasPrefix(k, p.Name+" ") })
			d.mu.Unlock()
			for what, l := range p.Limits {
				if l.Said != "" {
					said[what] = l.Said
				}
			}
		}
		answer(w, said)
	})
	mux.HandleFunc("POST /round", func(w http.ResponseWriter, r *http.Request) {
		round(r.FormValue("believe") == "1")
		answer(w, d.status(up()))
	})
	mux.HandleFunc("POST /do/{cmd}", func(w http.ResponseWriter, r *http.Request) {
		if err := d.Operate(context.WithoutCancel(r.Context()), r.PathValue("cmd"), r.FormValue("name"), r.FormValue("subject")); err != nil {
			http.Error(w, err.Error(), http.StatusConflict)
		} else if r.PathValue("cmd") == "forget" {
			fmt.Fprintln(w, "It is nobody's now, and goes on as it is: whoever has its password gets in, unless it was shut before (off). link gives it another password.")
		} else if p := d.People.ByName(r.FormValue("name")); r.PathValue("cmd") == "on" && p != nil && p.Linked {
			fmt.Fprintf(w, "Nobody asks the provider about them until they sign in on https://sso.%s: tell them to.\n", d.Domain)
		} else if r.PathValue("cmd") == "link" && d.Disk {
			fmt.Fprintf(w, "Files in Nextcloud of who had the account before are not opened to them. If it is the same person: components/nextcloud/ctl.sh %s same %s. If not, `delete` in place of `same` removes those files for good.\n", d.Domain, r.FormValue("name"))
		}
	})
	return mux
}

// ctl is the other end: `sso ctl CMD ...` in the same container.
func ctl(socket string, args []string, out io.Writer) error {
	c := &http.Client{Timeout: 10 * time.Minute, Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return new(net.Dialer).DialContext(ctx, "unix", socket)
		}}}
	if len(args) == 0 {
		return errors.New("ctl list | status | check | believe | off NAME | on NAME | link NAME IDENTIFIER | forget NAME")
	}
	var res *http.Response
	var err error
	switch cmd := args[0]; {
	case cmd == "list" || cmd == "status":
		res, err = c.Get("http://sso/" + cmd)
	case cmd == "limits" && len(args) > 1:
		res, err = c.Get("http://sso/limits?" + url.Values{"name": {args[1]}}.Encode())
	case cmd == "check":
		res, err = c.PostForm("http://sso/round", nil)
	case cmd == "believe":
		res, err = c.PostForm("http://sso/round", url.Values{"believe": {"1"}})
	case len(args) > 1:
		v := url.Values{"name": {args[1]}}
		if len(args) > 2 {
			v.Set("subject", args[2])
		}
		res, err = c.PostForm("http://sso/do/"+url.PathEscape(cmd), v)
	default:
		return errors.New(cmd + ": whose?")
	}
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		b, _ := io.ReadAll(io.LimitReader(res.Body, 4096))
		return fmt.Errorf("%s", b)
	}
	if args[0] != "list" {
		_, err = io.Copy(out, res.Body)
		return err
	}
	var all []listed
	if err := json.NewDecoder(res.Body).Decode(&all); err != nil {
		return err
	}
	t := tabwriter.NewWriter(out, 0, 0, 2, ' ', 0)
	fmt.Fprintln(t, "ACCOUNT\tIS\tTHE PROVIDER LAST SAID YES\tIDENTIFIER THERE")
	for _, p := range all {
		is, seen := "open", "not signed in yet"
		if p.Linked {
			is = "linked, to be opened at the first visit"
			if !p.Checked.IsZero() {
				is = "opened by the operator, not asked about until the next visit"
			}
		}
		if p.doubt() {
			is = "open, but was refused by the provider: the page is closed until `on`"
		}
		if p.Shut != "" {
			is = "shut by the " + p.Shut
			if strings.HasPrefix(p.Why, errorsAlone) {
				is += " (errors alone)"
			}
		}
		if p.Before {
			is += ", of the provider before"
		}
		if p.OldKey {
			is += ", with a password of the old key"
		}
		if !p.Checked.IsZero() {
			seen = p.Checked.Format("2006-01-02 15:04 MST")
		}
		fmt.Fprintf(t, "%s\t%s\t%s\t%s\n", p.Name, is, seen, p.Subject)
	}
	return t.Flush()
}

func listenSocket(path string) (net.Listener, error) {
	if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	l, err := net.Listen("unix", path)
	if err != nil {
		return nil, err
	}
	return l, os.Chmod(path, 0o600)
}
