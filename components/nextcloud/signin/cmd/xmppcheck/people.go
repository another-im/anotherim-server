package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
	"time"

	"dev.another.im/another-im/deltagram/engine/internal/xmppauth"
)

const (
	peopleEvery = time.Minute
	peopleWait  = 10 * time.Second
	peopleMax   = 32 << 20
	peopleToken = "SSO_PEOPLE_TOKEN"
)

// people asks a sign-on service, where the deployment has one, who was shut
// out or got a new password: their open connections end and the remembered
// password is forgotten. An answer that does not come, or is no list,
// changes nothing.
type people struct {
	url, token, domain string
	started            time.Time
	forget             func(name string)
	end                func(address string) error
	log                *slog.Logger
	client             *http.Client

	mu   sync.Mutex        // for who asks isShut
	seen map[string]person // by the prepared name, as last told
	said bool              // that it does not answer
}

type person struct {
	Shut  *bool  `json:"shut"`
	Mark  string `json:"mark"`
	Since int64  `json:"since"`
	shut  bool   // held shut until the list says otherwise
}

func newPeople(at, token, domain string) (*people, error) {
	u, err := url.Parse(at)
	if err != nil || u.Scheme != "http" && u.Scheme != "https" || u.Host == "" {
		return nil, errors.New("-people: not an http address")
	}
	if len(token) < minToken {
		return nil, fmt.Errorf("-people needs the token in %s, at least %d characters", peopleToken, minToken)
	}
	return &people{url: at, token: token, domain: domain, started: time.Now(), client: &http.Client{
		Timeout: peopleWait,
		// the token goes to that address alone
		Transport:     &http.Transport{Proxy: nil},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}}, nil
}

func (p *people) run(ctx context.Context) {
	for tick := time.NewTicker(peopleEvery); ; {
		p.round(ctx)
		select {
		case <-ctx.Done():
			tick.Stop()
			return
		case <-tick.C:
		}
	}
}

func (p *people) round(ctx context.Context) {
	list, err := p.ask(ctx)
	if err != nil {
		if ctx.Err() == nil && !p.said {
			p.log.Warn("the sign-on service does not say who was shut out; it is asked every minute, and until then nobody is put out", "why", err)
			p.said = true
		}
		return
	}
	if p.said {
		p.log.Info("the sign-on service answers again")
		p.said = false
	}
	// (only this goroutine writes p.seen, so it may read without the lock)
	now := make(map[string]person, len(list))
	// A name that is not in the list is as it was: whoever was shut is not
	// open again by that.
	for name, was := range p.seen {
		now[name] = was
	}
	for local, one := range list {
		name, err := xmppauth.PrepareName(local+"@"+p.domain, p.domain)
		if err != nil || one.Shut == nil || one.Mark == "" {
			continue
		}
		was, known := p.seen[name]
		out := ""
		switch {
		case *one.Shut:
			one.shut = true // ended below, in this round and each that follows
		case known && was.Mark != one.Mark, !known && one.Since > p.started.Unix():
			out = "a new password"
		}
		if out != "" {
			p.forget(name)
			if err := p.end(name + "@" + p.domain); err != nil {
				p.log.Error("connections not ended", "account", name+"@"+p.domain, "why", err)
				continue // the old mark stays: once more in the next round
			}
			p.log.Info("open connections end", "account", name+"@"+p.domain, "why", out)
		}
		if one.shut && !was.shut {
			p.log.Info("open connections end", "account", name+"@"+p.domain, "why", "shut out")
		}
		now[name] = one
	}
	p.mu.Lock()
	p.seen = now
	p.mu.Unlock()
	// At each answer, and not at the first alone: somebody may have come in
	// once more by a password remembered somewhere.
	for name, one := range now {
		if one.shut {
			p.forget(name)
			if err := p.end(name + "@" + p.domain); err != nil {
				p.log.Error("connections not ended", "account", name+"@"+p.domain, "why", err)
			}
		}
	}
}

// isShut says whether address, as somebody signed in with it, is shut out.
func (p *people) isShut(address string) bool {
	name, err := xmppauth.PrepareName(address, p.domain)
	if err != nil {
		return false
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.seen[name].shut
}

// policy answers Postfix's question before each mail that is sent on port
// 465 (SMTPD_POLICY_README): a connection that was open when its owner was
// shut out sends no more. On anything it cannot read it says nothing against.
func (p *people) policy(ln net.Listener) {
	for {
		c, err := ln.Accept()
		if errors.Is(err, net.ErrClosed) {
			return
		}
		if err != nil { // out of descriptors, or the like: it passes
			p.log.Error("a question of the mail server's not taken", "why", err)
			time.Sleep(200 * time.Millisecond)
			continue
		}
		go func() {
			defer c.Close()
			who, in := "", bufio.NewScanner(io.LimitReader(c, 1<<20))
			for in.Scan() {
				if v, ok := strings.CutPrefix(in.Text(), "sasl_username="); ok {
					who = v
				} else if in.Text() == "" {
					said := "DUNNO"
					if p.isShut(who) {
						said = "421 4.7.0 this account is closed"
					}
					if _, err := io.WriteString(c, "action="+said+"\n\n"); err != nil {
						return
					}
					who = ""
				}
			}
		}()
	}
}

func (p *people) ask(ctx context.Context) (map[string]person, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, p.url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+p.token)
	res, err := p.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return nil, errors.New(res.Status)
	}
	body, err := io.ReadAll(io.LimitReader(res.Body, peopleMax+1))
	if err != nil {
		return nil, err
	}
	var list map[string]person
	if len(body) > peopleMax || json.Unmarshal(body, &list) != nil || list == nil {
		return nil, errors.New("the answer is no list of people")
	}
	return list, nil
}

// endOn writes the addresses whose connections are to end on the file
// descriptor fd, a line each, for one who may end them.
func endOn(fd int) (func(string) error, error) {
	f := os.NewFile(uintptr(fd), "ended")
	if f == nil {
		return nil, errors.New("-end-fd: no such descriptor")
	}
	if _, err := f.Stat(); err != nil {
		return nil, fmt.Errorf("-end-fd: %w", err)
	}
	return func(address string) error { _, err := io.WriteString(f, address+"\n"); return err }, nil
}
