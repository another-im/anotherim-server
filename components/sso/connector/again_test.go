// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net/http/httptest"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"testing"
	"time"
)

// What a reading found in shutting and in linking anew, a test for each.

// moved puts another provider in place of the present one, as make env does
// with SSO_OTHER_PROVIDER=1; its people have other identifiers.
func (r *rig) moved() (before string) {
	before = r.stand.URL
	r.stand = newStand(r.T)
	r.start(testKey, "")
	return before
}

func (r *rig) codeFor(name string) string {
	return regexp.MustCompile(`\d{8}`).FindString(r.acc.told[len(r.acc.told)-1])
}

func TestAnotherProvider(t *testing.T) {
	r := newRig(t)
	var all []string
	for i := range 10 {
		all = append(all, fmt.Sprintf("p%d", i))
	}
	r.people(all...)
	old := r.moved()
	r.stand.gone = map[string]bool{} // it knows none of the tokens of before
	for _, n := range all {
		r.stand.gone["u-"+n] = true
	}
	r.desk.Round(t.Context(), false)
	r.must("nobody of before is asked about", len(r.acc.shut) == 0 && r.desk.trouble == "" && r.desk.status(true).Before == 10)

	r.stand.gone = map[string]bool{}
	for _, n := range all[:6] {
		_, err := r.come("new-"+n, n)
		r.must("the way by the code, not `another person's`", errors.As(err, new(needCode)))
		p, err := r.desk.Link(t.Context(), personKey(r.stand.URL, "new-"+n), r.codeFor(n))
		r.must("linked", err == nil && p.Name == n && r.acc.password[n] == r.desk.Keys.Password(p))
	}
	r.must("each account has one person", len(r.desk.People.All()) == 10 && r.desk.People.Get(personKey(old, "u-p0")) == nil)
	r.stand.gone = map[string]bool{}
	for _, n := range all {
		r.stand.gone["u-"+n] = true
	}
	r.desk.Round(t.Context(), true)
	r.must("the four who have not come yet go on", len(r.acc.shut) == 0)
	r.start(testKey, "")
	r.must("and all that is kept", len(r.desk.People.All()) == 10)

	// who was shut at the provider of before is no way in for a namesake
	r = newRig(t)
	r.people("ann", "bob", "cid")
	r.stand.gone["u-ann"] = true
	r.desk.Round(t.Context(), false)
	r.moved()
	_, err := r.come("new", "ann")
	r.must("an account that is shut goes to nobody by its name", isNo(err) && r.acc.shut["ann"] && len(r.acc.told) == 0)
}

// Eight errors in a row end the asking. Who was not asked has said nothing.
func TestNotAskedIsNotSilence(t *testing.T) {
	r := newRig(t)
	var left, good []string
	for i := range 12 {
		left = append(left, fmt.Sprintf("a%02d", i))
	}
	for i := range 20 {
		good = append(good, fmt.Sprintf("z%02d", i))
	}
	r.people(left...)
	r.people(good...)
	shut := func() (n int) {
		for _, g := range good {
			if r.acc.shut[g] {
				n++
			}
		}
		return
	}
	for range 40 { // rounds of which many end early
		r.odd(left...)
		r.later(time.Hour)
		r.desk.asked = r.desk.asked.Add(-time.Hour)
		r.must("nobody who is there is shut", shut() == 0)
	}
	gone := 0
	for _, n := range left {
		if r.acc.shut[n] {
			gone++
		}
	}
	r.must(fmt.Sprintf("and who has left is, in the end (%d of 12)", gone), gone == 12)
	r.odd(left...)
	r.must("those shut before end nobody's asking", r.desk.trouble == "")
}

// The last look at those of whom only errors came ends early too.
func TestNotLookedAtOnceMore(t *testing.T) {
	r := newRig(t)
	names := strings.Fields("a0 a1 a2 a3 a4 a5 a6 a7 a8 a9 b0 b1 b2 good1 good2 good3 yes1 yes2")
	r.people(names...)
	key := func(n string) string { return personKey(r.stand.URL, "u-"+n) }
	r.stand.odd, r.desk.silent = map[string]bool{}, map[string]time.Time{}
	var failed []string
	for _, n := range names[:16] {
		r.stand.odd["u-"+n] = !strings.HasPrefix(n, "good") // an error about them too, just now, but no more
		r.desk.silent[key(n)] = time.Now().Add(-25 * time.Hour)
		failed = append(failed, key(n))
	}
	long := r.desk.silentLong(t.Context(), []string{key("yes1"), key("yes2")}, answers{failed: failed})
	r.must("who left is among them", len(long) >= 8)
	for _, n := range []string{"good1", "good2", "good3"} {
		r.must(n+" is not", !slices.Contains(long, key(n)))
	}
}

func TestTimeNotAskedDoesNotCount(t *testing.T) {
	r := newRig(t)
	r.people("ann", "bob", "cid")
	key := personKey(r.stand.URL, "u-ann")
	yes := []string{personKey(r.stand.URL, "u-bob"), personKey(r.stand.URL, "u-cid")}
	r.stand.odd = map[string]bool{"u-ann": true}
	ctx := t.Context()
	r.desk.silentLong(ctx, yes, answers{failed: []string{key}})
	r.later(time.Hour)
	r.desk.asked = r.desk.asked.Add(-time.Hour)
	r.desk.silentLong(ctx, yes, answers{failed: []string{key}})
	r.later(25 * time.Hour) // a day in which nobody asked about her
	r.desk.asked = r.desk.asked.Add(-25 * time.Hour)
	r.desk.silentLong(ctx, yes, answers{skipped: []string{key}})
	r.must("not a day of silence", len(r.desk.silentLong(ctx, yes, answers{failed: []string{key}})) == 0)
	r.later(24 * time.Hour)
	r.must("the hour of before is not lost", len(r.desk.silentLong(ctx, yes, answers{failed: []string{key}})) == 1)
}

func TestForgetAndLink(t *testing.T) {
	r := newRig(t)
	r.people("ann", "bob", "cid")
	ctx := t.Context()
	pw := r.acc.password["ann"]
	r.stand.gone["u-ann"] = true
	r.desk.Round(ctx, false)
	r.must("shut", r.acc.shut["ann"])
	r.desk.Operate(ctx, "forget", "ann", "")
	r.must("linked", r.desk.Operate(ctx, "link", "ann", "u-new") == nil)
	var list strings.Builder
	rec := httptest.NewRecorder()
	r.desk.ctlHandler(func() bool { return true }, nil).ServeHTTP(rec, httptest.NewRequest("GET", "/list", nil))
	io.Copy(&list, rec.Body)
	r.must("the list does not call it open", strings.Contains(list.String(), `"linked":true`))
	_, err := r.come("u-new", "whatever")
	r.must("open at the first sign-in", err == nil && !r.acc.shut["ann"] && !r.desk.People.ByName("ann").Linked)

	// an open one: the former holder is out at once, not when the new one comes
	pw = r.acc.password["bob"]
	r.desk.Operate(ctx, "forget", "bob", "")
	r.must("linked", r.desk.Operate(ctx, "link", "bob", "u-2") == nil && r.acc.password["bob"] != pw)

	// the same person again: no password of before comes back
	pw = r.acc.password["cid"]
	time.Sleep(1100 * time.Millisecond)
	r.desk.Operate(ctx, "forget", "cid", "")
	r.must("linked to the same", r.desk.Operate(ctx, "link", "cid", "u-cid") == nil && r.acc.password["cid"] != pw)
	pw = r.acc.password["cid"]
	time.Sleep(1100 * time.Millisecond)
	r.desk.Operate(ctx, "forget", "cid", "")
	r.must("and once more", r.desk.Operate(ctx, "link", "cid", "u-cid") == nil && r.acc.password["cid"] != pw)

	r.must("an account that is not there", r.desk.Operate(ctx, "link", "nobody", "u-3") != nil && r.desk.People.ByName("nobody") == nil)
	r.acc.away = true
	r.desk.Operate(ctx, "forget", "bob", "")
	r.must("nor without the server's word", r.desk.Operate(ctx, "link", "bob", "u-2") != nil && r.desk.People.ByName("bob") == nil)
}

func TestEmailMustBeVerified(t *testing.T) {
	r := newRig(t)
	r.desk.NameFrom = "email"
	mail := func(sub, address string, v any) error {
		c := map[string]any{"email": address}
		if v != nil {
			c["email_verified"] = v
		}
		_, err := r.desk.Arrive(t.Context(), &Identity{Issuer: r.stand.URL, Subject: sub, Refresh: "r-" + sub, Claims: c})
		return err
	}
	for _, v := range []any{nil, false, "false", 1} {
		err := mail("u-1", "ann@corp.example", v)
		r.must(fmt.Sprint("no name by ", v), isNo(err) && strings.Contains(err.Error(), "preferred_username") && len(r.acc.password) == 0)
	}
	r.must("a name by a verified one", mail("u-1", "ann@corp.example", true) == nil && r.acc.password["ann"] != "")

	r = newRig(t)
	r.desk.Allow, _ = ParseRule("email=boss@corp.example, groups=chat")
	err := mail("u-1", "boss@corp.example", false)
	r.must("nor past the rule", isNo(err) && strings.Contains(err.Error(), "OIDC_ALLOW"))
	r.must("verified", r.desk.Allow.Allows(map[string]any{"email": "boss@corp.example", "email_verified": true}))
	r.must("the rule's other half goes on", r.desk.Allow.Allows(map[string]any{"groups": []any{"chat"}}))
}

func TestLettersOfOtherScripts(t *testing.T) {
	r := newRig(t)
	for _, n := range []string{"\u212Aate", "mar\u212A"} { // the sign for kelvin, whose small letter is k
		_, err := r.desk.nameOf(map[string]any{"preferred_username": n})
		r.must("no name: "+n, isNo(err))
	}
}

// The answer to the adding is lost: by a reload, or a server that takes long.
func TestAnswerLost(t *testing.T) {
	r := newRig(t)
	r.acc.mute = true
	_, err := r.come("u-1", "ann")
	r.must("status says so", r.desk.status(true).Making == 1)
	r.must("made, and nobody knows", err != nil && !isNo(err) && r.acc.password["ann"] != "" && len(r.desk.People.All()) == 0)
	_, err = r.come("u-2", "ann")
	r.must("the name is kept meanwhile", isNo(err))
	r.acc.mute = false
	p, err := r.come("u-1", "ann")
	r.must("the next visit has it", err == nil && r.desk.Keys.Password(p) == r.acc.password["ann"] && len(r.acc.told) == 0)

	r = newRig(t)
	r.acc.mute = true
	r.come("u-1", "ann")
	r.acc.mute = false
	r.start("fedcba9876543210fedcba9876543210", testKey) // and the key is turned before anybody comes
	r.desk.Settle(t.Context(), true)
	q := r.desk.People.ByName("ann")
	r.must("or the next connection to the server", q != nil && !q.Making && r.acc.password["ann"] == r.desk.Keys.Password(q))

	// an account that is somebody's is not taken for ours
	r = newRig(t)
	r.acc.password["ann"] = "her own"
	r.acc.mute = true
	r.come("u-1", "ann")
	r.acc.mute = false
	r.desk.Settle(t.Context(), true)
	_, err = r.come("u-1", "ann")
	r.must("the code is asked for", errors.As(err, new(needCode)) && r.acc.password["ann"] == "her own")

	// nor one that is shut, which would else be neither ours nor not
	r = newRig(t)
	r.acc.password["ann"], r.acc.shut["ann"] = "her own", true
	r.acc.mute = true
	r.come("u-1", "ann")
	r.acc.mute = false
	r.desk.Settle(t.Context(), true)
	r.must("not left hanging", r.desk.status(true).Making == 0 && r.acc.shut["ann"] && r.acc.password["ann"] == "her own")

	// not made at all
	r = newRig(t)
	r.acc.away = true
	r.come("u-1", "ann")
	r.acc.away = false
	r.desk.Settle(t.Context(), true)
	r.must("made afterwards", r.acc.password["ann"] != "" && len(r.desk.People.All()) == 1)
}

func TestReloadInTheFirstVisit(t *testing.T) {
	r := newRig(t)
	r.acc.slow = make(chan struct{})
	b := &browser{r: r}
	back := b.toProvider("/start")
	req := httptest.NewRequest("GET", "https://sso.test"+back, nil)
	req.Header.Set("Cookie", cookie+"="+b.cookie)
	ctx, reload := contextWithCancel(req)
	done := make(chan struct{})
	go func() { r.web.Handler().ServeHTTP(httptest.NewRecorder(), ctx); close(done) }()
	time.Sleep(50 * time.Millisecond)
	reload()
	time.Sleep(50 * time.Millisecond)
	close(r.acc.slow)
	<-done
	r.must("it is ended without the browser", len(r.desk.People.All()) == 1)
	code, page := (&browser{r: r}).signIn()
	r.must("and the next visit shows it", code == 200 && passwordRE.FindString(page) == r.acc.password["ann"])
}

func TestSignInOfAWhileAgo(t *testing.T) {
	r := newRig(t)
	r.stand.authed = time.Now().Add(-time.Hour)
	b := &browser{r: r}
	code, page := b.signIn()
	r.must("asked for", r.stand.query.Get("max_age") == "300" && r.stand.query.Get("prompt") == "")
	r.must("no password by a session of an hour ago", code == 403 && passwordRE.FindString(page) == "" && strings.Contains(page, `href="/start?again=1"`) && len(r.acc.password) == 0)
	r.stand.authed = time.Now()
	res := b.do("GET", b.toProvider("/start?again=1"), nil)
	r.must("the second time the password is asked for", res.StatusCode == 200 && r.stand.query.Get("prompt") == "login")
	r.stand.authed = time.Now().Add(-4 * time.Minute)
	code, _ = (&browser{r: r}).signIn()
	r.must("some minutes are good", code == 200)
	r.stand.authed = time.Now().Add(-time.Hour)
	res = b.do("GET", b.toProvider("/disk?"+url.Values{"state": {strings.Repeat("s", 40)}, "proof": {strings.Repeat("p", 43)}}.Encode()), nil)
	r.must("the disk, which is shown no password, takes the session", res.StatusCode == 303 && r.stand.query.Get("max_age") == "")
}

func TestMarks(t *testing.T) {
	r := newRig(t)
	r.people("ann", "bob")
	look := func(name string) (mark string, since float64) {
		req := httptest.NewRequest("GET", "http://sso:8081/people", nil)
		req.Header.Set("Authorization", "Bearer tok")
		rec := httptest.NewRecorder()
		r.web.Inner().ServeHTTP(rec, req)
		one := decode(t, rec.Body.Bytes())[name].(map[string]any)
		return one["mark"].(string), one["since"].(float64)
	}
	ann, since := look("ann")
	bob, _ := look("bob")
	r.must("each their own, of now", ann != bob && len(ann) == 16 && time.Since(time.Unix(int64(since), 0)) < time.Minute)
	r.must("the same the next time", func() bool { m, _ := look("ann"); return m == ann }())
	r.desk.NewPassword(t.Context(), personKey(r.stand.URL, "u-ann"))
	next, _ := look("ann")
	r.must("another with a new password", next != ann)
	r.desk.Operate(t.Context(), "forget", "ann", "")
	r.desk.Operate(t.Context(), "link", "ann", "u-2")
	last, _ := look("ann")
	r.must("and with another person", last != next && last != ann)
	r.must("no password in it", !strings.Contains(r.acc.password["ann"], last))
}

// A provider whose identifiers are made of names: who is shut may come back
// as somebody else, so nothing opens by itself, and the files are nobody's
// until the operator says so.
func TestNamed(t *testing.T) {
	dex := func(id string) string { // as Dex makes them: a protobuf message of the user's and the connector's ID
		return base64.RawURLEncoding.EncodeToString([]byte("\n" + string(rune(len(id))) + id + "\x12\x04ldap"))
	}
	for sub, is := range map[string]bool{"bob": true, "BOB": true, "ldap|bob": true, "uid=bob,ou=people,dc=corp": true, "bob@corp.test": true,
		dex("bob"): true, "r.smith": true, "u-bob": false, "bobby": false, "8b3d6691-1424-440f-91f1-1b7b59fc35ee": false, dex("8b3d6691-1424-440f-91f1-1b7b59fc35ee"): false, "104467": false} {
		if got := ofTheName(sub, "bob", map[string]any{"email": "r.smith@corp.test"}); got != is {
			t.Error(sub, got)
		}
	}
	r := newRig(t)
	ctx := t.Context()
	_, err := r.come("ann", "ann")
	r.must("she has an account", err == nil)
	r.people("bob", "cid", "dan", "eve", "fay")
	was := r.desk.People.ByName("ann").holder()
	r.stand.gone["ann"], r.stand.gone["u-bob"] = true, true
	r.desk.Round(ctx, false)
	r.must("both shut", r.acc.shut["ann"] && r.acc.shut["bob"])
	r.stand.gone = map[string]bool{}
	r.desk.Round(ctx, false)
	r.must("bob is opened by itself, ann is not", !r.acc.shut["bob"] && r.acc.shut["ann"])
	_, err = r.come("ann", "ann")
	r.must("nor by a sign-in", isNo(err) && r.acc.shut["ann"])
	r.must("the list says why", strings.Contains(r.desk.People.ByName("ann").Why, "the operator alone"))
	r.desk.Operate(ctx, "on", "ann", "")
	p, err := r.come("ann", "ann")
	r.must("the operator opens it, and she is who she was", err == nil && !r.acc.shut["ann"] && p.holder() == was)
	time.Sleep(1100 * time.Millisecond) // (a person met anew counts from another second)
	r.desk.Operate(ctx, "forget", "ann", "")
	r.desk.Operate(ctx, "link", "ann", "ann")
	p, err = r.come("ann", "ann")
	r.must("given to somebody of the name, it is another person's", err == nil && p.holder() != was)

	// a no that nobody was shut for, since it came for too many at once: known all the same
	r = newRig(t)
	for _, n := range []string{"ann", "bob", "cid"} {
		_, err := r.come(n, n)
		r.must(n+" comes", err == nil)
	}
	r.stand.gone["ann"], r.stand.gone["bob"] = true, true
	r.desk.Round(ctx, false)
	r.must("nobody is shut for it", len(r.acc.shut) == 0 && r.desk.trouble != "")
	_, err = r.come("bob", "bob")
	r.must("who comes as bob now is not taken for him", isNo(err))
	r.stand.gone["bob"] = false
	r.desk.Round(ctx, false)
	_, err = r.come("bob", "bob")
	r.must("nor once the provider says yes to the name again, though his chat goes on", isNo(err) && !r.acc.shut["bob"])
	_, err = r.desk.NewPassword(ctx, personKey(r.stand.URL, "bob"))
	r.must("and makes no password", isNo(err))
	r.stand.gone["bob"] = true
	r.desk.Operate(ctx, "on", "bob", "")
	r.desk.Round(ctx, false)
	r.desk.Round(ctx, true)
	r.must("opened by the operator he is not shut again for the token of before", !r.acc.shut["bob"] && r.acc.shut["ann"])
	r.stand.gone["bob"] = false
	_, err = r.come("bob", "bob")
	r.must("and comes", err == nil && !r.desk.People.ByName("bob").Linked && r.desk.People.ByName("bob").Refresh != "")

	// the same where the provider has only errors for who is gone (Dex)
	r = newRig(t)
	for _, n := range []string{"ann", "bob", "cid", "dan", "eve"} {
		_, err := r.come(n, n)
		r.must(n+" comes", err == nil)
	}
	gone := func(names ...string) {
		r.stand.odd = map[string]bool{}
		for _, n := range names {
			r.stand.odd[n] = true
		}
		r.desk.Round(ctx, false)
	}
	gone("ann", "bob", "cid")
	r.later(25 * time.Hour)
	gone("ann", "bob", "cid")
	r.must("three of five at once: held", len(r.acc.shut) == 0 && strings.Contains(r.desk.trouble, "believe"))
	gone()
	_, err = r.come("bob", "bob")
	r.must("bob may be another by now", isNo(err))
	_, err = r.come("dan", "dan")
	r.must("dan is not", err == nil)

	// linked by the operator, who has no claims to see it by
	r = newRig(t)
	r.acc.password["r.smith"] = "x"
	r.must("linked", r.desk.Operate(ctx, "link", "r.smith", "rsmith") == nil)
	was = r.desk.People.ByName("r.smith").holder()
	p, err = r.come("rsmith", "rsmith")
	r.must("seen at the first visit", err == nil && p.Name == "r.smith" && p.Named && p.holder() != was)
}

// Whose the files are: the same over a new password and a new key, another
// for another person who has the name.
func TestHolder(t *testing.T) {
	r := newRig(t)
	r.people("ann")
	raw := ""
	look := func() (person string, made float64) {
		req := httptest.NewRequest("GET", "http://sso:8081/people", nil)
		req.Header.Set("Authorization", "Bearer tok")
		rec := httptest.NewRecorder()
		r.web.Inner().ServeHTTP(rec, req)
		raw = rec.Body.String()
		one := decode(t, rec.Body.Bytes())["ann"].(map[string]any)
		return one["person"].(string), one["made"].(float64)
	}
	ann, made := look()
	r.must("said, with when the account was made", len(ann) == 32 && time.Since(time.Unix(int64(made), 0)) < time.Minute)
	r.people("bob")
	for name, n := range map[string]int{"?name=ann": 1, "?name=nobody": 0, "?name=": 0, "": 2} {
		req := httptest.NewRequest("GET", "http://sso:8081/people"+name, nil)
		req.Header.Set("Authorization", "Bearer tok")
		rec := httptest.NewRecorder()
		r.web.Inner().ServeHTTP(rec, req)
		all := decode(t, rec.Body.Bytes())
		r.must("one by name "+name, len(all) == n && (n != 1 || all["ann"].(map[string]any)["person"] == ann))
	}
	key := personKey(r.stand.URL, "u-ann")
	r.must("not the key we know the person by", ann != key)
	r.desk.NewPassword(t.Context(), key)
	next, since := look()
	r.must("the same with a new password", next == ann && since == made)
	r.desk.Operate(t.Context(), "forget", "ann", "")
	r.desk.Operate(t.Context(), "link", "ann", "u-2")
	other, made := look()
	r.must("the operator gave it to them, and that is said", r.desk.People.ByName("ann").Handed && !r.desk.People.ByName("bob").Handed && strings.Contains(raw, `"handed":true`) && strings.Contains(raw, `"handed":false`))
	r.must("another for another person, whose account was not made for them", other != ann && made == 0)
	r.desk.Operate(t.Context(), "forget", "ann", "")
	r.desk.Operate(t.Context(), "link", "ann", "u-ann")
	back, _ := look()
	r.must("and hers again", back == ann)
	// at another provider the same person is a stranger, but for the code in chat
	was := r.desk.People.ByName("ann")
	now := &Person{Issuer: "https://another.test", Subject: "x", Name: "ann"}
	r.must("a stranger there", now.holder() != ann)
	r.desk.Issuer = now.Issuer
	r.desk.codes = map[string]*linkCode{now.key(): {person: now, code: "12345678", until: time.Now().Add(time.Minute)}}
	was.Made = 77
	r.desk.People.Put(was)
	p, err := r.desk.Link(t.Context(), now.key(), "12345678")
	r.must("by the code the one they were", err == nil && p.holder() == ann && p.Made == 77)
	back, made = look()
	r.must("which is said", back == ann && made == 77)
	r.must("handed to them once, and so still", r.desk.People.ByName("ann").Handed)
}
