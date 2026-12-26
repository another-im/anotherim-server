// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"
)

func (r *rig) come(sub, name string) (*Person, error) {
	return r.desk.Arrive(context.Background(), &Identity{Issuer: r.stand.URL, Subject: sub, Refresh: "r-" + sub, Claims: map[string]any{"preferred_username": name}})
}

func (r *rig) people(names ...string) {
	r.Helper()
	for _, n := range names {
		if _, err := r.come("u-"+n, n); err != nil {
			r.Fatal(n, err)
		}
	}
}

func isNo(err error) bool { return errors.As(err, new(No)) }

func TestNames(t *testing.T) {
	r := newRig(t)
	for name, want := range map[string]string{"Ann": "ann", "bob@corp.example": "bob", " c.d-e_f ": "c.d-e_f",
		"": "", "admin": "", "Admin@corp": "", "jürgen": "", "аnn": "", "a b": "", "x/y": "", ".x": "", "1234567890123456": "", "a\nb": "", strings.Repeat("a", 65): ""} {
		got, err := r.desk.nameOf(map[string]any{"preferred_username": name})
		if got != want || (err == nil) == (want == "") {
			t.Errorf("%q: %q, %v", name, got, err)
		}
	}
	if _, err := r.desk.nameOf(map[string]any{"preferred_username": 7}); !isNo(err) {
		t.Error("a number is no name")
	}
}

func TestTwoClaimOneName(t *testing.T) {
	r := newRig(t)
	r.people("ann")
	pw := r.acc.password["ann"]
	_, err := r.come("u-2", "ann")
	r.must("the second is refused, nothing sent or changed", isNo(err) && r.acc.password["ann"] == pw && len(r.acc.told) == 0)
	r.must("the operator parts and links", r.desk.Operate(t.Context(), "link", "ann", "u-2") != nil &&
		r.desk.Operate(t.Context(), "forget", "ann", "") == nil && r.desk.Operate(t.Context(), "link", "ann", "u-2") == nil)
	p, err := r.come("u-2", "whatever")
	r.must("then it is the second's, with a password of their own", err == nil && p.Name == "ann" && r.acc.password["ann"] == r.desk.Keys.Password(p) && r.acc.password["ann"] != pw)
}

func TestAccountThatExists(t *testing.T) {
	r := newRig(t)
	r.acc.password["ann"] = "her own"
	var need needCode
	_, err := r.come("u-1", "ann")
	r.must("a code is asked for, nothing changed", errors.As(err, &need) && r.acc.password["ann"] == "her own" && len(r.desk.People.All()) == 0)
	r.come("u-1", "ann")
	r.must("one message, however often", len(r.acc.told) == 1)
	key := personKey(r.stand.URL, "u-1")
	code := regexp.MustCompile(`\d{8}`).FindString(r.acc.told[0])
	for range codeTries - 1 {
		_, err = r.desk.Link(t.Context(), key, "x")
		r.must("wrong", errors.As(err, &need))
	}
	r.must("another person's try is not this one's", func() bool { _, e := r.desk.Link(t.Context(), personKey(r.stand.URL, "u-9"), code); return isNo(e) }())
	p, err := r.desk.Link(t.Context(), key, " "+code+" ")
	r.must("linked", err == nil && p.Name == "ann" && r.acc.password["ann"] == r.desk.Keys.Password(p))
	_, err = r.desk.Link(t.Context(), key, code)
	r.must("once", isNo(err))

	r = newRig(t)
	r.acc.password["ann"] = "her own"
	r.come("u-1", "ann")
	key = personKey(r.stand.URL, "u-1")
	for range codeTries {
		r.desk.Link(t.Context(), key, "x")
	}
	_, err = r.desk.Link(t.Context(), key, regexp.MustCompile(`\d{8}`).FindString(r.acc.told[0]))
	r.must("too many wrong ones", isNo(err) && r.acc.password["ann"] == "her own")
}

func TestLeaving(t *testing.T) {
	r := newRig(t)
	r.people("ann", "bob", "cid")
	ctx := t.Context()
	r.stand.gone["u-ann"] = true
	r.desk.Round(ctx, false)
	r.must("ann is shut, the others are not", r.acc.shut["ann"] && len(r.acc.shut) == 1 && r.desk.trouble == "")
	_, err := r.desk.NewPassword(ctx, personKey(r.stand.URL, "u-ann"))
	r.must("no new password for her", isNo(err))
	r.stand.gone = map[string]bool{}
	r.desk.Round(ctx, false)
	r.must("the provider says yes again: open", !r.acc.shut["ann"])

	r.desk.Operate(ctx, "off", "bob", "")
	r.desk.Round(ctx, false)
	_, err = r.come("u-bob", "bob")
	r.must("the operator's word stands", r.acc.shut["bob"] && isNo(err))
	r.desk.Operate(ctx, "on", "bob", "")
	r.must("until taken back", !r.acc.shut["bob"])

	r.stand.broken = true
	r.desk.Round(ctx, false)
	r.must("an error shuts nobody", len(r.acc.shut) == 0 && r.desk.trouble != "")
	r.stand.broken = false
	r.stand.Close()
	r.desk.Round(ctx, false)
	r.must("nor a provider that is away", len(r.acc.shut) == 0 && r.desk.trouble != "")
}

func TestManyAtOnce(t *testing.T) {
	r := newRig(t)
	r.people("ann", "bob", "cid")
	r.stand.gone = map[string]bool{"u-ann": true, "u-bob": true}
	r.desk.Round(t.Context(), false)
	r.must("held", len(r.acc.shut) == 0 && strings.Contains(r.desk.trouble, "2 of 3"))
	r.desk.Round(t.Context(), true)
	r.must("believed", len(r.acc.shut) == 2 && r.desk.trouble == "")
	r.stand.gone["u-cid"] = true
	r.desk.Round(t.Context(), false)
	r.must("the last one within the hour is held too", len(r.acc.shut) == 2 && strings.Contains(r.desk.trouble, "3 of 3"))
	r.desk.Round(t.Context(), true)
	r.must("and believed", len(r.acc.shut) == 3)
}

func TestManyOneAfterTheOther(t *testing.T) {
	r := newRig(t)
	r.people("ann", "bob", "cid", "dan", "eve")
	for _, n := range []string{"ann", "bob", "cid", "dan", "eve"} {
		r.stand.gone["u-"+n] = true
		r.desk.Round(t.Context(), false)
	}
	r.must("held from the third on", len(r.acc.shut) == 2 && strings.Contains(r.desk.trouble, "5 of 5"))
	for _, p := range r.desk.People.All() { // two hours later
		if p.Shut != "" {
			p.Refused = p.Refused.Add(-2 * time.Hour)
			r.desk.People.Put(p)
		}
	}
	r.stand.gone = map[string]bool{"u-ann": true, "u-bob": true, "u-cid": true}
	r.desk.Round(t.Context(), false)
	r.must("those of before count no more", len(r.acc.shut) == 3 && r.desk.trouble == "")
}

// later lets time go by since the first of the errors.
func (r *rig) later(by time.Duration) {
	for k, v := range r.desk.silent {
		r.desk.silent[k] = v.Add(-by)
	}
}

func (r *rig) odd(names ...string) {
	r.stand.odd = map[string]bool{}
	for _, n := range names {
		r.stand.odd["u-"+n] = true
	}
	r.desk.Round(r.Context(), false)
}

func TestOddProvider(t *testing.T) {
	r := newRig(t)
	var log strings.Builder
	r.desk.Log = slog.New(slog.NewTextHandler(&log, nil))
	r.people("ann", "bob", "cid")
	pw := r.acc.password["ann"]
	r.odd("ann", "bob", "cid") // its directory is away
	r.later(25 * time.Hour)
	r.odd("ann", "bob", "cid")
	r.must("errors about everybody shut nobody, however long", len(r.acc.shut) == 0 && strings.Contains(r.desk.trouble, "3 of 3"))
	r.odd("ann")
	r.must("nor do errors about one, at first; but it is said", len(r.acc.shut) == 0 && strings.Contains(r.desk.trouble, "1 of 3"))
	r.later(23 * time.Hour)
	r.odd("ann")
	r.must("nor for most of a day", len(r.acc.shut) == 0)
	r.odd("ann", "bob", "cid")
	r.later(2 * time.Hour)
	r.odd("ann")
	r.must("an outage in between: the day begins anew", len(r.acc.shut) == 0)
	r.later(23 * time.Hour)
	r.odd("ann", "bob")
	r.later(2 * time.Hour)
	r.odd("ann")
	r.must("one other alone is not enough", len(r.acc.shut) == 0)
	r.later(25 * time.Hour)
	r.odd("ann")
	r.must("a whole day of it: shut", r.acc.shut["ann"] && len(r.acc.shut) == 1)
	r.must("and named as what it is", strings.Contains(log.String(), errorsAlone) && !strings.Contains(log.String(), "refuses this person"))
	r.odd("ann")
	r.must("who is shut is no trouble any more", r.desk.trouble == "" && r.acc.shut["ann"])
	r.desk.Operate(t.Context(), "on", "ann", "")
	r.odd("ann")
	r.must("the operator opens, and that holds for another day", len(r.acc.shut) == 0)
	r.later(25 * time.Hour)
	r.odd("ann")
	r.must("shut once more", r.acc.shut["ann"])
	p, err := r.come("u-ann", "ann")
	r.must("a good sign-in opens, with the same password", err == nil && len(r.acc.shut) == 0 && r.desk.Keys.Password(p) == pw && r.acc.password["ann"] == pw && p.Why == "")
}

// The outage begins in the very round in which the day is over: the others
// were answered before this person's last error, and are not after it.
func TestOddProviderOutageAtTheEnd(t *testing.T) {
	r := newRig(t)
	r.people("ann", "bob", "cid")
	r.odd("ann")
	r.later(25 * time.Hour)
	asked := 0
	r.stand.asked = func(sub string) {
		if sub == "u-ann" {
			if asked++; asked == 2 { // the last look at her
				r.stand.broken = true
			}
		}
	}
	r.desk.Round(t.Context(), false)
	r.must("nobody is shut", asked == 2 && len(r.acc.shut) == 0)
}

func TestOddProviderFewPeople(t *testing.T) {
	for _, names := range [][]string{{"ann"}, {"ann", "bob"}} {
		r := newRig(t)
		r.people(names...)
		for range 4 {
			r.odd("ann")
			r.later(25 * time.Hour)
		}
		r.must("with one or two people errors never shut, but are said", len(r.acc.shut) == 0 && strings.Contains(r.desk.trouble, "1 of"))
	}
}

type directory struct{ errs []error }

func (d *directory) Check(context.Context) error {
	if len(d.errs) == 0 {
		return nil
	}
	e := d.errs[0]
	d.errs = d.errs[1:]
	return e
}

func TestDirectoryAway(t *testing.T) {
	r := newRig(t)
	r.people("ann")
	away := errors.New("away")
	r.stand.gone["u-ann"] = true
	for _, errs := range [][]error{{away}, {nil, away}} {
		r.desk.Directory = &directory{errs}
		r.desk.Round(t.Context(), false)
		r.must("one person alone, and not shut", len(r.acc.shut) == 0 && strings.Contains(r.desk.trouble, "directory"))
	}
	r.desk.Round(t.Context(), false)
	r.must("the directory answers: shut", r.acc.shut["ann"])
}

func TestAllow(t *testing.T) {
	rule, err := ParseRule("groups=chat, realm_access.roles=staff")
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		claims map[string]any
		in     bool
	}{
		{map[string]any{"groups": []any{"x", "chat"}}, true},
		{map[string]any{"groups": "chat"}, true},
		{map[string]any{"groups": "chatter"}, false},
		{map[string]any{"realm_access": map[string]any{"roles": []any{"staff"}}}, true},
		{map[string]any{"groups": []any{}}, false},
		{nil, false},
	} {
		if rule.Allows(c.claims) != c.in {
			t.Error(c)
		}
	}
	if _, err := ParseRule("groups"); err == nil {
		t.Error("half a rule")
	}
	r := newRig(t)
	r.people("ann", "bob", "cid")
	r.desk.Allow = rule
	r.stand.change = func(c map[string]any) {
		if c["sub"] != "u-ann" {
			c["groups"] = []string{"chat"}
		}
	}
	r.desk.Round(t.Context(), false)
	r.must("out of the group: shut", r.acc.shut["ann"] && len(r.acc.shut) == 1)
	_, err = r.come("u-ann", "ann")
	r.must("and not let in", isNo(err))
}

func TestNoIDTokenAtRefresh(t *testing.T) {
	r := newRig(t)
	r.people("ann")
	r.stand.noID = true
	r.stand.person = map[string]any{"sub": "u-ann"}
	r.desk.Round(t.Context(), false)
	r.must("asked at userinfo", r.desk.trouble == "" && len(r.acc.shut) == 0)
	r.stand.person["sub"] = "u-else"
	r.desk.Round(t.Context(), false)
	r.must("another person's answer is an error", r.desk.trouble != "" && len(r.acc.shut) == 0)
}

func TestServerAway(t *testing.T) {
	r := newRig(t)
	r.people("ann", "bob", "cid")
	r.acc.away = true
	_, err := r.come("u-dan", "dan")
	r.must("an error, and nothing kept", err != nil && !isNo(err) && len(r.desk.People.All()) == 3)
	r.stand.gone["u-ann"] = true
	r.desk.Round(t.Context(), false)
	r.acc.away = false
	r.desk.Settle(t.Context(), true)
	r.must("told once it is back", r.acc.shut["ann"])
	r.acc.shut = map[string]bool{} // its database came from a backup
	r.desk.Settle(t.Context(), true)
	r.must("and told again", r.acc.shut["ann"] && len(r.acc.shut) == 1)
}

// Nobody keeps a password of the key before: not who was opened by the
// operator and has no token for now, nor who was linked and has not come.
func TestTurnKeyForAll(t *testing.T) {
	r := newRig(t)
	ctx := t.Context()
	for _, n := range []string{"ann", "bob", "cid"} {
		_, err := r.come(n, n)
		r.must(n+" comes", err == nil)
	}
	r.stand.gone["ann"], r.stand.gone["bob"] = true, true
	r.desk.Round(ctx, false)
	r.desk.Operate(ctx, "on", "bob", "")
	r.acc.password["old"] = "her own"
	r.must("linked", r.desk.Operate(ctx, "link", "old", "u-old") == nil)
	r.must("nobody asks about these two", r.desk.status(true).Unasked == 2)
	was := map[string]string{}
	for n, pw := range r.acc.password {
		was[n] = pw
	}
	const next = "fedcba9876543210fedcba9876543210"
	r.acc.away = true
	r.start(next, testKey)
	r.desk.Settle(ctx, true)
	r.must("not done, and not said to be", r.desk.status(true).OldKey == 4)
	r.acc.away = false
	r.start(next, testKey)
	r.desk.Settle(ctx, true)
	r.must("done for all", r.desk.status(true).OldKey == 0)
	for _, p := range r.desk.People.All() {
		r.must(p.Name+"'s is another, and the new key's", r.acc.password[p.Name] != was[p.Name] && r.acc.password[p.Name] == r.desk.Keys.Password(p))
	}
	r.start(next, "")
	r.stand.gone = map[string]bool{}
	for n, sub := range map[string]string{"bob": "bob", "old": "u-old"} {
		p, err := r.come(sub, n)
		r.must(n+" comes, and is asked about from now on", err == nil && p.Refresh != "" && r.acc.password[n] == r.desk.Keys.Password(p))
	}
	r.must("none left", r.desk.status(true).Unasked == 0)
}

func TestTurnKey(t *testing.T) {
	r := newRig(t)
	r.people("ann", "bob", "cid")
	r.stand.gone["u-cid"] = true
	r.desk.Round(t.Context(), false)
	was := fmt.Sprint(r.acc.password)
	const next = "fedcba9876543210fedcba9876543210"
	r.acc.away = true
	r.start(next, testKey)
	r.desk.Settle(t.Context(), true)
	r.must("not done while the server is away", r.desk.status(true).OldKey == 3)
	r.acc.away = false
	r.start(next, testKey)
	r.desk.Settle(t.Context(), true)
	r.must("all have new ones", r.desk.status(true).OldKey == 0 && fmt.Sprint(r.acc.password) != was && r.acc.shut["cid"])
	for _, p := range r.desk.People.All() {
		r.must("the new key's", r.acc.password[p.Name] == r.desk.Keys.Password(p))
	}
	r.start(next, "") // the old one is thrown away
	r.stand.gone = map[string]bool{}
	r.desk.Round(t.Context(), false)
	r.must("the provider can still be asked", r.desk.trouble == "" && !r.acc.shut["cid"])
}

func TestBrokenOff(t *testing.T) {
	r := newRig(t)
	p := &Person{Issuer: r.stand.URL, Subject: "u-1", Name: "ann", Making: true}
	if err := r.desk.People.Put(p); err != nil {
		t.Fatal(err)
	}
	r.acc.password["ann"] = "somebody's"
	_, e := r.come("u-1", "ann")
	r.must("nor while it runs on", errors.As(e, new(needCode)) && r.acc.password["ann"] == "somebody's")
	r.desk.People.Put(p)
	r.start(testKey, "")
	r.desk.Settle(t.Context(), true)
	_, e = r.come("u-2", "ann")
	r.must("the name is not kept for who broke off", errors.As(e, new(needCode)))
	_, err := r.come("u-1", "ann")
	r.must("an account whose maker is unknown is not given away", errors.As(err, new(needCode)) && r.acc.password["ann"] == "somebody's")

	// the password was being changed when it ended
	r = newRig(t)
	r.people("ann")
	r.acc.away = true
	key := personKey(r.stand.URL, "u-ann")
	was := r.desk.People.Get(key).Count
	if _, err := r.desk.NewPassword(t.Context(), key); err == nil {
		t.Fatal("changed?")
	}
	r.acc.away = false
	r.start(testKey, "")
	r.desk.Settle(t.Context(), false)
	q := r.desk.People.Get(key)
	r.must("it is done afterwards", q.Count > was && r.acc.password["ann"] == r.desk.Keys.Password(q))
}

func TestFiles(t *testing.T) {
	r := newRig(t)
	r.people("ann")
	files, _ := filepath.Glob(r.dir + "/*")
	b, _ := os.ReadFile(files[0])
	st, _ := os.Stat(files[0])
	r.must("one file, its owner's alone, without the token or a password", len(files) == 1 && st.Mode().Perm() == 0o600 &&
		!strings.Contains(string(b), "r-u-ann") && !strings.Contains(string(b), r.acc.password["ann"]))
	os.WriteFile(filepath.Join(r.dir, "0.json"), b, 0o600)
	_, err := OpenPeople(r.dir)
	r.must("a file under another's name is refused", err != nil)
}

func TestPasswords(t *testing.T) {
	k, _ := NewKeys(testKey)
	o, _ := NewKeys(testKey + "x")
	p := &Person{Issuer: "https://a", Subject: "bc"}
	seen := map[string]bool{}
	for _, q := range []string{k.Password(p), o.Password(p), k.Password(&Person{Issuer: "https://ab", Subject: "c"}), k.Password(&Person{Issuer: "https://a", Subject: "bc", Count: 1})} {
		seen[q] = true
	}
	if len(seen) != 4 {
		t.Error("two are the same")
	}
	s := k.Seal("one", []byte("x"))
	if _, err := k.Unseal("two", s); err == nil {
		t.Error("sealed for one, good for two")
	}
	if _, err := NewKeys("short"); err == nil {
		t.Error("a short key")
	}
}
