// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"maps"
	"math"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// What an account may keep: its files, and its messages. The provider may say
// it, by the claims quota_files and quota_messages: a size as quota.sh takes
// it, or several (of the person and of each group), of which the largest holds.
var limited = []string{"files", "messages"}

// Limit is what is known of one of them.
type Limit struct {
	Said string `json:"said,omitempty"` // by the provider
	Set  string `json:"set,omitempty"`  // at the server, the last
	Why  string `json:"why,omitempty"`  // the server has not what was said, or the claim is no size
}

var sizeWord = regexp.MustCompile(`^(0|[1-9][0-9]{0,15})([KMGT]?)$`)

// size reads a word as the server does; ok is false for one it would refuse.
func size(what, word string) (bytes float64, ok bool) {
	if word == "unlimited" {
		return math.Inf(1), true
	}
	m := sizeWord.FindStringSubmatch(word)
	if m == nil {
		return 0, false
	}
	n, _ := strconv.ParseFloat(m[1], 64)
	if m[2] != "" {
		n *= math.Pow(1024, float64(1+strings.Index("KMGT", m[2])))
	}
	return n, n < 1<<53 && (what == "files" || n >= 1<<20)
}

// said gives the largest size among the claim's words, and the first that is none.
func said(claims map[string]any, what string) (largest, bad string) {
	words, ok := claims["quota_"+what].([]any)
	if v := claims["quota_"+what]; !ok && v != nil {
		words = []any{v}
	}
	most := -1.0
	for _, w := range words {
		word := ""
		switch w := w.(type) {
		case string:
			word = strings.TrimSpace(w)
		case float64: // a number of bytes
			word = strconv.FormatFloat(w, 'f', -1, 64)
		default:
			word = fmt.Sprintf("%T", w)
		}
		if word == "" { // an attribute that is there and empty
			continue
		}
		if n, ok := size(what, word); !ok {
			bad = word
		} else if n > most {
			largest, most = word, n
		}
	}
	return largest, bad
}

// limits hands on what the provider says about p, when it is another than
// what the server has. Without a claim nothing is touched. It never keeps
// anybody from signing in.
func (d *Desk) limits(ctx context.Context, p *Person, claims map[string]any) {
	if !d.Limits {
		return
	}
	now := map[string]Limit{}
	for _, what := range limited {
		was := p.Limits[what]
		word, bad := said(claims, what)
		l := Limit{Said: word, Set: was.Set}
		if bad != "" {
			l.Why = fmt.Sprintf("the provider says %q, which is no size such as 5G or unlimited", clip(bad))
		}
		try := p.Name + " " + what + " " + word
		d.mu.Lock()
		lately := was.Why != "" && time.Since(d.tried[try]) < time.Hour // (the server measures the account for each no)
		d.mu.Unlock()
		if word != "" && was.Set != word && lately {
			l.Why = cmp.Or(l.Why, was.Why)
		} else if word != "" && was.Set != word {
			switch err := d.Accounts.Limit(ctx, p.Name, what, word); {
			case err == nil:
				l.Set = word
				d.Log.Info("the provider's limit is set", "account", p.Name, "what", what, "limit", word)
			case errors.Is(err, errKeepsMore):
				l.Why = word + " was not set: " + err.Error() + ". To have it: scripts/quota.sh " + d.Domain + " set " + p.Name + " " + what + " " + word + " --yes"
			case errors.As(err, new(refused)):
				l.Why = word + " was not set: " + err.Error()
			default: // the server is away: at the next round
				l.Why = was.Why
			}
			if l.Why != "" {
				d.mu.Lock()
				if d.tried == nil {
					d.tried = map[string]time.Time{}
				}
				d.tried[try] = time.Now()
				d.mu.Unlock()
			}
		}
		if l.Why != "" && l.Why != was.Why {
			d.Log.Warn("a limit the provider says", "account", p.Name, "what", what, "trouble", l.Why)
		}
		if word == "" && was.Said != "" {
			d.Log.Info("the provider says no limit any more: the last one stays, and quota.sh changes it", "account", p.Name, "what", what)
		}
		if word == "" { // what was set is quota.sh's to change from here on
			l.Set = ""
		}
		if l != (Limit{}) {
			now[what] = l
		}
	}
	if !maps.Equal(now, p.Limits) {
		p.Limits = now
		if err := d.People.Put(p); err != nil {
			d.Log.Error("cannot keep a person's file", "account", p.Name, "err", err)
		}
	}
}
