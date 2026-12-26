// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"cmp"
	"context"
	"crypto/rand"
	"crypto/subtle"
	"errors"
	"fmt"
	"log/slog"
	"maps"
	"math/big"
	mrand "math/rand/v2"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
)

// Accounts is what the desk asks of the XMPP server (Server; a stand-in in
// the tests).
type Accounts interface {
	Add(ctx context.Context, name, password string) error
	SetPassword(ctx context.Context, name, password string) error
	Shut(ctx context.Context, name string) error
	Open(ctx context.Context, name string) error
	Opens(ctx context.Context, name, password string) (bool, error)
	Limit(ctx context.Context, name, what, limit string) error
	ShutEverywhere(ctx context.Context, names []string) error
	Tell(name, text string) error
}

// Asker is the provider's side of the rounds.
type Asker interface {
	Ask(ctx context.Context, subject, refresh string) (*Identity, error)
}

// Directory is what the provider has its people from, where we know it.
type Directory interface {
	Check(ctx context.Context) error
}

// Desk is where a person at the provider meets an account on the server.
type Desk struct {
	Domain    string
	Issuer    string // the provider's name: only its people are asked about
	NameFrom  string // the claim an account's name is proposed by
	Allow     Rule
	Reserved  map[string]bool
	Keys      *Keys
	Old       *Keys // the key before, while it is being turned
	People    *People
	Accounts  Accounts
	Provider  Asker
	Directory Directory // nil without one
	Log       *slog.Logger

	// Silent is how long errors alone may come about one person, while the
	// provider answers about others, until that is taken for its no.
	Silent time.Duration

	Disk bool // there is Nextcloud beside it: said to the operator at `link`

	// Limits: the provider's word on how much an account may keep is taken.
	Limits bool

	mu       sync.Mutex
	silent   map[string]time.Time      // since when, by the person's key
	asked    time.Time                 // when the last round did
	claims   map[string]map[string]any // of this round's yes, by the person's key: for their limits, once who has left is shut
	tried    map[string]time.Time      // when the server last refused a limit
	unseen   string                    // the nodes that could not be gone to
	codes    map[string]*linkCode      // by the person's key
	lastGood time.Time                 // the last round in which the provider answered
	trouble  string                    // the last round's, empty when there was none
}

// A linkCode goes by chat to an account that exists, to be typed on the page.
type linkCode struct {
	person *Person
	code   string
	tries  int
	until  time.Time
}

const (
	codeTries = 5
	codeFor   = 10 * time.Minute
)

// No is a refusal the person is told, in the page's words.
type No struct{ Why string }

func (n No) Error() string { return n.Why }

// needCode: the account exists; the person must show it is theirs.
type needCode struct{ name string }

func (n needCode) Error() string { return "the account " + n.name + " exists" }

var goodName = regexp.MustCompile(`^[a-z0-9][a-z0-9._-]{0,63}$`)
var anyCase = regexp.MustCompile(`^[A-Za-z0-9._-]*$`)
var guestName = regexp.MustCompile(`^[0-9]{16,}$`) // the rooms' guests' (docs/guests.md)

// nameOf is the account name a person's claim proposes.
func (d *Desk) nameOf(claims map[string]any) (string, error) {
	v, _ := claim(claims, d.NameFrom).(string)
	raw, _, _ := strings.Cut(strings.TrimSpace(v), "@")
	name := strings.ToLower(raw)
	switch {
	case v == "":
		return "", No{"The sign-in did not say your name (" + d.NameFrom + ")."}
	case d.NameFrom == "email" && !verified(claims):
		return "", No{unverified + "OIDC_NAME=preferred_username, or another claim, gives a name without the address."}
	case !anyCase.MatchString(raw) || !goodName.MatchString(name) || guestName.MatchString(name):
		return "", No{"Your name there has characters that an address here cannot have: only a to z, digits and . _ - are possible."}
	case d.Reserved[name]:
		return "", No{"Your name there, " + name + ", is reserved here."}
	}
	return name, nil
}

const unverified = "The sign-in service does not say that your e-mail address is verified (email_verified), so it counts for nothing here. For your administrator: "

// Arrive is a person who has just signed in at the provider. The answer is
// the person with an open account, or a No, or needCode, or that something
// is out of order.
func (d *Desk) Arrive(ctx context.Context, id *Identity) (*Person, error) {
	key := personKey(id.Issuer, id.Subject)
	defer d.People.Lock(key)()
	p, half := d.People.Get(key), (*Person)(nil)
	if p != nil && p.Making {
		p, half = nil, p
	}
	if !d.Allow.Allows(id.Claims) {
		d.Log.Info("not among those who may sign in", "subject", id.Subject)
		if p != nil && p.Shut == "" {
			d.shut(ctx, p, byProvider, "not among those who may sign in")
		}
		if d.Allow.email() && !verified(id.Claims) {
			return nil, No{unverified + "OIDC_ALLOW can go by another claim, such as groups."}
		}
		return nil, No{"You are not among those who may use this service."}
	}
	if p == nil {
		return d.first(ctx, id, half)
	}
	if p.Shut == byOperator {
		return nil, No{"Your account was closed by the administrator of this service."}
	}
	if p.Linked && !p.Named && ofTheName(p.Subject, p.Name, id.Claims) { // (the operator's link had no claims to see it by)
		p.Named, p.Holder = true, nameHolder(p)
	}
	if p.Named && (p.Shut != "" || p.doubt()) {
		d.Log.Warn("not opened by itself: the provider cannot say whether this is the person it was shut for; `on` when it is, `forget` and `link` when not", "account", p.Name, "subject", p.Subject)
		return nil, No{"An account of your name was closed here. Ask your administrator, who can open it when it was yours."}
	}
	if id.Refresh != "" {
		p.Refresh = d.Keys.Seal("refresh "+key, []byte(id.Refresh))
	} else if p.Refresh == "" {
		return nil, d.noRefresh(id)
	}
	p.Checked, p.Refused = time.Now().UTC(), time.Time{}
	if p.Key != d.Keys.ID { // a password this key did not make: it was broken off, or the key was turned
		if err := d.setPassword(ctx, p); err != nil {
			return nil, err
		}
	}
	if p.Shut != "" || p.Linked { // (who was linked by the operator may have an account that was shut before)
		if err := d.Accounts.Open(ctx, p.Name); err != nil {
			return nil, err
		}
		p.Shut, p.Why, p.Told, p.Linked = "", "", false, false
		d.Log.Info("opened again", "account", p.Name, "subject", p.Subject)
	}
	if err := d.People.Put(p); err != nil {
		return nil, err
	}
	d.limits(ctx, p, id.Claims)
	return p, nil
}

func (d *Desk) noRefresh(id *Identity) error {
	d.Log.Error("the provider gave no refresh token, without which nobody would learn that this person has left: allow offline_access for this client", "subject", id.Subject)
	return No{"The sign-in service is not set up for this yet (offline access)."}
}

// first is a person without an account; half is what was begun for them and
// had no answer.
func (d *Desk) first(ctx context.Context, id *Identity, half *Person) (*Person, error) {
	if id.Refresh == "" {
		return nil, d.noRefresh(id)
	}
	p := half
	if p == nil {
		name, err := d.nameOf(id.Claims)
		if err != nil {
			d.Log.Warn("no account for this person", "why", err, "subject", id.Subject)
			return nil, err
		}
		p = newPerson(id.Issuer, id.Subject, name, id.Claims)
		p.Key, p.Making = d.Keys.ID, true
		if p.Named {
			d.Log.Warn("the provider's identifier is made of the name: once shut, this account is opened by the operator alone, for somebody else may have the name by then (docs/sso.md)", "account", name, "subject", id.Subject)
		}
	}
	p.Checked, p.Refresh = time.Now().UTC(), d.Keys.Seal("refresh "+p.key(), []byte(id.Refresh))
	// kept first: what cannot be written must not become an account
	if err := d.People.Put(p); errors.Is(err, errTaken) {
		if d.before(p.Name) != nil { // they may be that person, at the provider of today
			return nil, d.sendCode(p)
		}
		d.Log.Warn("two persons claim one name", "account", p.Name, "refused", id.Subject)
		return nil, No{"The address " + p.Name + "@" + d.Domain + " belongs to another person, or was shut before. Ask your administrator."}
	} else if err != nil {
		return nil, err
	}
	err := d.make(ctx, p, half != nil)
	if errors.Is(err, errExists) {
		return nil, d.sendCode(p)
	} else if err == nil {
		d.limits(ctx, p, id.Claims)
	}
	return p, err
}

// before is who has the name since another provider was asked, with an open
// account; nil when nobody is that.
func (d *Desk) before(name string) *Person {
	if p := d.People.ByName(name); p != nil && p.Issuer != d.Issuer && p.Shut == "" && !p.Making {
		return p
	}
	return nil
}

// make has the account made for p, whose file is there. Without an answer
// the file stays, for nobody knows whether it was made: the next visit or
// round does it again. An account that is there then is p's when it opens
// with p's password, which nobody else can know; and else, as at the first
// time, somebody's: errExists, and p's file is gone.
func (d *Desk) make(ctx context.Context, p *Person, again bool) error {
	err := d.Accounts.Add(ctx, p.Name, d.Keys.Password(p))
	if again && errors.Is(err, errExists) {
		keys := []*Keys{d.Keys}
		if d.Old != nil {
			keys = append(keys, d.Old)
		}
		for _, k := range keys {
			is, e := d.Accounts.Opens(ctx, p.Name, k.Password(p))
			if e != nil {
				return fmt.Errorf("whether the account is the one begun: %w", e)
			}
			if is {
				p.Key, err = k.ID, nil
				break
			}
		}
	}
	switch {
	case err == nil:
		p.Making, p.Made = false, int(time.Now().Unix())
		if err := d.People.Put(p); err != nil {
			return err
		}
		d.Log.Info("account made", "account", p.Name, "subject", p.Subject)
		if p.Key != d.Keys.ID {
			return d.setPassword(ctx, p)
		}
		return nil
	case errors.Is(err, errExists), errors.As(err, new(refused)):
		if e := d.People.Remove(p); e != nil {
			d.Log.Error("cannot remove a person's file", "err", e)
			return e
		}
	default:
		d.Log.Warn("no answer whether an account was made; asked again at the next visit or round", "account", p.Name, "err", err)
	}
	return err
}

func (d *Desk) sendCode(p *Person) error {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.codes == nil {
		d.codes = map[string]*linkCode{}
	}
	for k, c := range d.codes {
		if time.Now().After(c.until) {
			delete(d.codes, k)
		}
	}
	if c := d.codes[p.key()]; c != nil { // sent already: not once more for every reload
		c.person.Refresh = p.Refresh
		return needCode{p.Name}
	}
	n, err := rand.Int(rand.Reader, big.NewInt(1e8))
	if err != nil {
		return err
	}
	c := &linkCode{person: p, code: fmt.Sprintf("%08d", n), until: time.Now().Add(codeFor)}
	if err := d.Accounts.Tell(p.Name, "Somebody signed in with the company's sign-in and says that this account is theirs. If that was you, type this code on the page: "+
		c.code+"\nIt is good for ten minutes. If it was not you, do nothing and give the code to nobody."); err != nil {
		return err
	}
	d.codes[p.key()] = c
	d.Log.Info("the account exists: a code was sent to it", "account", p.Name, "subject", p.Subject)
	return needCode{p.Name}
}

// Link ties an account that exists to the person who read the code there.
func (d *Desk) Link(ctx context.Context, key, code string) (*Person, error) {
	defer d.People.Lock(key)()
	d.mu.Lock()
	c := d.codes[key]
	if c == nil || time.Now().After(c.until) {
		d.mu.Unlock()
		return nil, No{"The code is no longer good. Sign in again for a new one."}
	}
	if c.tries >= codeTries {
		d.mu.Unlock()
		return nil, No{"Too many wrong codes. Wait ten minutes, then sign in again."}
	}
	c.tries++
	right := subtle.ConstantTimeCompare([]byte(strings.TrimSpace(code)), []byte(c.code)) == 1
	if right {
		delete(d.codes, key)
	}
	p := *c.person
	d.mu.Unlock()
	if !right {
		d.Log.Warn("a wrong code for an account that exists", "account", p.Name, "subject", p.Subject)
		return nil, needCode{p.Name}
	}
	p.Making = false
	if was := d.before(p.Name); was != nil {
		// (gone first: broken off here, the account is nobody's, and the next visit sends a code again)
		func() {
			defer d.People.Lock(was.key())()
			if was = d.before(p.Name); was != nil {
				p.Holder, p.Made, p.Handed = was.holder(), was.Made, was.Handed
				if e := d.People.Remove(was); e != nil {
					d.Log.Error("cannot remove a person's file", "err", e)
				}
			}
		}()
	}
	if err := d.setPassword(ctx, &p); errors.Is(err, errTaken) {
		return nil, No{"The address " + p.Name + "@" + d.Domain + " belongs to another person, or was shut before. Ask your administrator."}
	} else if err != nil {
		return nil, err
	}
	d.Log.Info("account linked", "account", p.Name, "subject", p.Subject)
	return &p, nil
}

// NewPassword makes the next one and signs every device out.
func (d *Desk) NewPassword(ctx context.Context, key string) (*Person, error) {
	defer d.People.Lock(key)()
	p := d.People.Get(key)
	if p == nil || p.Making || p.Shut != "" || p.doubt() {
		return nil, No{"Sign in again."}
	}
	p.Count = nextCount(p.Count)
	if err := d.setPassword(ctx, p); err != nil {
		return nil, err
	}
	d.Log.Info("new password", "account", p.Name)
	return p, nil
}

// setPassword gives the account the password of p's count and today's key.
// Until the server has it the file names no key, so that what is broken off
// here is done at the next visit or round.
func (d *Desk) setPassword(ctx context.Context, p *Person) error {
	p.Key = ""
	if err := d.People.Put(p); err != nil {
		return err
	}
	if err := d.Accounts.SetPassword(ctx, p.Name, d.Keys.Password(p)); err != nil {
		return err
	}
	p.Key = d.Keys.ID
	return d.People.Put(p)
}

const aloneOpens = "; the operator alone opens it again: the provider's identifier is made of the name"

func (d *Desk) shut(ctx context.Context, p *Person, who, why string) error {
	if p.Shut == "" || p.ShutAt.IsZero() {
		p.ShutAt = time.Now().UTC()
	}
	if p.Named && who == byProvider && !strings.HasSuffix(why, aloneOpens) { // (said again after a restart of the server)
		why += aloneOpens
	}
	p.Shut, p.Why, p.Told = who, why, false
	if err := d.People.Put(p); err != nil {
		d.Log.Error("cannot keep that an account is shut", "account", p.Name, "err", err)
		// the account is shut all the same
	}
	if err := d.Accounts.Shut(ctx, p.Name); err != nil {
		d.Log.Error("cannot shut an account now; tried again at the next round", "account", p.Name, "err", err)
		return err
	}
	p.Told = true
	d.Log.Info("shut", "account", p.Name, "by", who, "why", why, "subject", p.Subject)
	return d.People.Put(p)
}

// shutAgainFor: a node that has lost sight of the others lets somebody in by
// what it remembers, two hours at most (ejabberd.yml, cache_life_time).
const shutAgainFor = 3 * time.Hour

// everywhere shuts those shut lately at each node of a cluster by itself.
func (d *Desk) everywhere(ctx context.Context) {
	var names []string
	for _, p := range d.People.All() {
		if p.Shut != "" && time.Since(p.ShutAt) < shutAgainFor {
			names = append(names, p.Name)
		}
	}
	unseen := ""
	if len(names) > 0 {
		if err := d.Accounts.ShutEverywhere(ctx, names); err != nil {
			unseen = strings.ReplaceAll(err.Error(), "\n", "; ")
		}
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	if unseen != "" && unseen != d.unseen {
		d.Log.Warn("a node of the cluster could not be told who is shut; tried again at each round", "err", unseen)
	}
	d.unseen = unseen
}

// remember keeps of those who are made of their name that they were refused,
// though nobody is shut for it: whoever comes next by the name may be another.
func (d *Desk) remember(no []string) {
	for _, key := range no {
		func() {
			defer d.People.Lock(key)()
			if p := d.People.Get(key); p != nil && p.Named && p.Refused.IsZero() {
				p.Refused = time.Now().UTC()
				if err := d.People.Put(p); err != nil {
					d.Log.Error("cannot keep a person's file", "account", p.Name, "err", err)
				}
			}
		}()
	}
}

// Settle tells the server what it may not know: who is shut (all of them
// when it has just come back, perhaps from a backup), and the passwords of
// a new key; and finishes the accounts whose making had no answer.
func (d *Desk) Settle(ctx context.Context, all bool) {
	for _, q := range d.People.Making() {
		func() {
			defer d.People.Lock(q.key())()
			if p := d.People.Get(q.key()); p != nil && p.Making {
				d.make(ctx, p, true) // (it says itself what came of it)
			}
		}()
	}
	for _, q := range d.People.All() {
		if q.Key == d.Keys.ID && (q.Shut == "" || q.Told && !all) && (len(q.Limits) == 0 || !all) {
			continue
		}
		func() {
			defer d.People.Lock(q.key())()
			p := d.People.Get(q.key())
			if p == nil {
				return
			}
			if p.Key != d.Keys.ID {
				if p.Refresh != "" { // (without one: linked or opened by the operator, not come since)
					if t, err := d.refresh(p); err == nil {
						p.Refresh = d.Keys.Seal("refresh "+p.key(), t)
					}
				}
				if err := d.setPassword(ctx, p); err != nil {
					d.Log.Error("cannot set a password now; tried again at the next round", "account", p.Name, "err", err)
				}
			}
			if p.Shut != "" && (!p.Told || all) {
				d.shut(ctx, p, p.Shut, p.Why)
			}
			if all && len(p.Limits) > 0 { // (given again at the next round)
				p.Limits = maps.Clone(p.Limits)
				for what, l := range p.Limits {
					l.Set = ""
					p.Limits[what] = l
				}
				if err := d.People.Put(p); err != nil {
					d.Log.Error("cannot keep a person's file", "account", p.Name, "err", err)
				}
			}
		}()
	}
}

func (d *Desk) refresh(p *Person) ([]byte, error) {
	t, err := d.Keys.Unseal("refresh "+p.key(), p.Refresh)
	if err != nil && d.Old != nil {
		t, err = d.Old.Unseal("refresh "+p.key(), p.Refresh)
	}
	return t, err
}

// Round asks the provider about everybody, those it had refused too: a yes
// opens again. A refusal shuts, and so does no longer being among those who
// may sign in; a provider that is away, or any other error, shuts nobody.
//
// A refusal is not always one. Keycloak calls everybody of its directory
// disabled while the directory (LDAP) is away. So a refusal is believed when
// the directory, where we know it, answers before and after it is asked for
// again; and when more than half are refused at once, two at least, nobody
// more is shut until the operator says that it is so (believe). Those shut
// within the last hour count among them: a provider that remembers people
// for a while loses them one after the other.
func (d *Desk) Round(ctx context.Context, believe bool) {
	d.Settle(ctx, false)
	d.mu.Lock()
	d.claims = map[string]map[string]any{}
	d.mu.Unlock()
	began := time.Now()
	var ask, again []string // the open, and those shut before
	open, lately := 0, 0
	for _, p := range d.People.All() {
		if p.Issuer != d.Issuer { // of the provider before: this one would call everybody gone
			continue
		}
		if p.Shut == byProvider && time.Since(p.Refused) < time.Hour {
			lately++
		}
		if p.Shut != byOperator && p.Refresh != "" {
			if p.Shut == "" {
				ask = append(ask, p.key())
				open++
			} else {
				again = append(again, p.key())
			}
		}
	}
	// in another order each time: where the asking ends early, it is not always the same who are left out
	mrand.Shuffle(len(ask), func(i, j int) { ask[i], ask[j] = ask[j], ask[i] })
	a := d.askAll(ctx, ask)
	yes := append(a.yes, d.askAll(ctx, again).yes...) // (by themselves: many errors about these say nothing of the others)
	no := a.no
	why := map[string]string{} // but for a plain no
	for _, key := range d.silentLong(ctx, yes, a) {
		no, why[key] = append(no, key), errorsAlone
	}
	trouble := ""
	if n := len(a.failed) + len(a.skipped); n > 0 {
		trouble = fmt.Sprintf("%d of %d could not be asked about: %v", n, open, a.last)
	}
	if len(no) > 0 && d.Directory != nil {
		err := d.Directory.Check(ctx)
		if err == nil {
			b := d.askAll(ctx, no)
			no = append(b.no, slices.DeleteFunc(b.failed, func(key string) bool { return why[key] == "" })...)
			err = d.Directory.Check(ctx)
		}
		if err != nil {
			trouble, no = "the directory (LDAP) does not answer: "+err.Error(), nil
		}
	}
	if n := len(no) + lately; len(no) > 0 && n > 1 && 2*n > open+lately && !believe {
		trouble = fmt.Sprintf("%d of %d are refused at once or within the hour, which looks like a fault of the provider's; if it is so: ctl.sh believe", n, open+lately)
		d.remember(no)
		no = nil
	}
	if trouble != "" {
		d.Log.Warn("nobody is shut for this", "trouble", trouble)
	}
	for _, key := range no {
		func() {
			defer d.People.Lock(key)()
			// (somebody who signed in on the page meanwhile was not refused)
			if p := d.People.Get(key); p != nil && p.Shut == "" && p.Checked.Before(began) {
				if p.Refused.IsZero() {
					p.Refused = time.Now().UTC()
				}
				d.shut(ctx, p, byProvider, cmp.Or(why[key], "the provider refuses this person"))
			}
		}()
	}
	d.everywhere(ctx)
	d.mu.Lock()
	claims := d.claims
	d.claims = nil
	d.mu.Unlock()
	for key, c := range claims { // last: measuring what somebody keeps must hold up nobody's shutting
		func() {
			defer d.People.Lock(key)()
			if p := d.People.Get(key); p != nil && p.Shut == "" {
				d.limits(ctx, p, c)
			}
		}()
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	d.trouble = trouble
	if len(yes) > 0 || len(ask)+len(again) == 0 {
		d.lastGood = time.Now()
	}
}

// errorsAlone is why a person is shut whom the provider never refused.
const errorsAlone = "for a long time only errors came about this person, while others were answered"

// silentLong gives those of failed about whom only errors came for as long
// as d.Silent, though others were answered all the while. Not every provider
// says no as the standard has it (invalid_grant): Dex answers 500
// invalid_request for who has left, and the same for everybody while its
// directory is away. So an outage must never count: the time begins anew
// with each round in which fewer than two others were answered (with one or
// two people here it never runs), and at its end two others must be answered
// once more after this person's last error. About whom nobody asked there is
// no error either: the time that went by meanwhile is not counted.
func (d *Desk) silentLong(ctx context.Context, yes []string, a answers) (long []string) {
	d.mu.Lock()
	was, gap := d.silent, time.Since(d.asked)
	d.silent, d.asked = map[string]time.Time{}, time.Now()
	for _, key := range a.skipped {
		if since, ok := was[key]; ok && len(yes) >= 2 {
			d.silent[key] = since.Add(gap)
		}
	}
	for _, key := range a.failed {
		since, ok := was[key]
		if !ok || len(yes) < 2 {
			since = time.Now()
		}
		if d.silent[key] = since; time.Since(since) > d.Silent {
			long = append(long, key)
		}
	}
	d.mu.Unlock()
	if len(long) == 0 {
		return nil
	}
	long = d.askAll(ctx, long).failed
	if len(d.askAll(ctx, yes[:2]).yes) < 2 {
		return nil
	}
	return long
}

// answers are what askAll brings back: about whom came a yes, a no or an
// error, the last of the errors, and who was not asked at all.
type answers struct {
	yes, no, failed, skipped []string
	last                     error
}

// askAll asks about each, four at a time. After eight errors in a row it asks
// about nobody more.
func (d *Desk) askAll(ctx context.Context, keys []string) (a answers) {
	var mu sync.Mutex
	streak := 0
	work := make(chan string)
	var wg sync.WaitGroup
	for range 4 {
		wg.Go(func() {
			for key := range work {
				mu.Lock()
				away := streak >= 8 // not a timeout for each person
				mu.Unlock()
				if away {
					mu.Lock()
					a.skipped = append(a.skipped, key)
					mu.Unlock()
					continue
				}
				is, err := d.ask(ctx, key)
				mu.Lock()
				switch {
				case err != nil:
					a.last = err
					a.failed = append(a.failed, key)
					streak++
				case is:
					a.yes = append(a.yes, key)
					streak = 0
				default:
					a.no = append(a.no, key)
					streak = 0
				}
				mu.Unlock()
			}
		})
	}
	for _, key := range keys {
		work <- key
	}
	close(work)
	wg.Wait()
	return a
}

// ask uses one person's refresh token. A yes is kept, and opens what the
// provider's no had shut.
func (d *Desk) ask(ctx context.Context, key string) (yes bool, err error) {
	defer d.People.Lock(key)()
	p := d.People.Get(key)
	if p == nil || p.Shut == byOperator || p.Refresh == "" {
		return true, nil
	}
	t, err := d.refresh(p)
	if err != nil {
		return false, errors.New(p.Name + ": the refresh token is sealed with another key; it is replaced when the person signs in on the page")
	}
	id, err := d.Provider.Ask(ctx, p.Subject, string(t))
	if id != nil && id.Refresh != string(t) { // the used one may be good for nothing now
		p.Refresh = d.Keys.Seal("refresh "+key, []byte(id.Refresh))
		if e := d.People.Put(p); e != nil {
			return false, e
		}
	}
	if err != nil && !errors.Is(err, errGone) {
		return false, err
	}
	if err != nil || !d.Allow.Allows(id.Claims) {
		if p.Refused.IsZero() {
			p.Refused = time.Now().UTC()
		}
		return false, d.People.Put(p)
	}
	if p.Shut != "" && p.Named {
		return true, nil // (whoever has the name now)
	}
	if p.Shut != "" {
		if err := d.Accounts.Open(ctx, p.Name); err != nil {
			return false, err
		}
		p.Shut, p.Why, p.Told = "", "", false
		d.Log.Info("opened again: the provider says yes", "account", p.Name, "subject", p.Subject)
	}
	p.Checked = time.Now().UTC()
	if !p.Named { // (else the yes may be for whoever has the name now: only the operator ends the doubt)
		p.Refused = time.Time{}
	}
	if err := d.People.Put(p); err != nil {
		return true, err
	}
	d.mu.Lock()
	if d.claims != nil {
		d.claims[key] = id.Claims
	}
	d.mu.Unlock()
	return true, nil
}
