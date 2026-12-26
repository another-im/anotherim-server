// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"log/slog"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestSaid(t *testing.T) {
	for _, c := range []struct {
		claim        any
		largest, bad string
	}{
		{"5G", "5G", ""}, {nil, "", ""}, {"", "", ""}, {[]any{}, "", ""}, {" 5G ", "5G", ""},
		{[]any{"5G", "500M", "1T"}, "1T", ""}, {[]any{"1024K", "1M"}, "1024K", ""}, {[]any{"1T", "unlimited", "2T"}, "unlimited", ""},
		{[]any{"lots", "5G"}, "5G", "lots"}, {"5g", "", "5g"}, {"-1", "", "-1"}, {"1.5G", "", "1.5G"}, {"05", "", "05"}, {"9999999999T", "", "9999999999T"},
		{float64(5 << 30), "5368709120", ""}, {float64(-1), "", "-1"}, {1.5, "", "1.5"}, {true, "", "bool"}, {map[string]any{}, "", "map[string]interface {}"},
	} {
		if l, b := said(map[string]any{"quota_files": c.claim}, "files"); l != c.largest || b != c.bad {
			t.Errorf("%v: %q, %q", c.claim, l, b)
		}
	}
	if l, b := said(map[string]any{"quota_files": "0", "quota_messages": "0"}, "files"); l != "0" || b != "" {
		t.Error("no files at all is a limit")
	}
	if l, b := said(map[string]any{"quota_messages": "100K"}, "messages"); l != "" || b == "" {
		t.Error("of messages a limit under 1M is a slip, as with quota.sh")
	}
}

func TestLimits(t *testing.T) {
	r := newRig(t)
	var log strings.Builder
	r.desk.Log = slog.New(slog.NewTextHandler(&log, nil))
	claims := map[string]any{}
	r.stand.change = func(c map[string]any) {
		for k, v := range claims {
			c[k] = v
		}
	}
	round := func() { r.desk.Round(t.Context(), false) }
	r.people("ann", "bob")
	round()
	r.must("no claim: nothing is touched", r.acc.limited == 0)

	claims["quota_files"] = []any{"1G", "5G"}
	round()
	r.must("the largest, for everybody it is said of", r.acc.limit["ann files"] == "5G" && r.acc.limit["bob files"] == "5G" && len(r.acc.limit) == 2)
	round()
	r.must("given once", r.acc.limited == 2)
	claims["quota_files"] = "unlimited"
	round()
	r.must("another", r.acc.limit["ann files"] == "unlimited")

	r.acc.keeps["ann"] = true
	claims["quota_messages"] = "64M"
	round()
	round()
	r.must("messages are not deleted without a word: refused, the other has it", r.acc.limit["ann messages"] == "" && r.acc.limit["bob messages"] == "64M")
	r.must("said once in the log, with the operator's way", strings.Count(log.String(), "a limit the provider says") == 1 && strings.Contains(log.String(), "set ann messages 64M --yes"))
	r.must("and in the status as long as it is so", strings.HasPrefix(r.desk.status(true).Limits, "ann, messages: 64M was not set"))
	n0 := r.acc.limited
	round()
	r.must("not measured again at each round", r.acc.limited == n0)
	r.acc.keeps["ann"] = false // the operator said yes, and the oldest are gone: quota.sh asked first
	rec := httptest.NewRecorder()
	r.desk.ctlHandler(func() bool { return true }, nil).ServeHTTP(rec, httptest.NewRequest("GET", "/limits?name=ann", nil))
	r.must("what quota.sh is told", strings.Contains(rec.Body.String(), `"messages":"64M"`))
	round()
	r.must("then it is set", r.acc.limit["ann messages"] == "64M" && r.desk.status(true).Limits == "")

	claims["quota_files"] = "a lot"
	n := r.acc.limited
	round()
	r.must("no size: ignored, and named", r.acc.limited == n && r.acc.limit["ann files"] == "unlimited" && strings.Contains(r.desk.status(true).Limits, `"a lot"`))
	delete(claims, "quota_files")
	delete(claims, "quota_messages")
	round()
	r.must("said no more: the last stays, and is quota.sh's again", r.acc.limited == n && len(r.desk.People.ByName("ann").Limits) == 0 && r.desk.status(true).Limits == "")

	claims["quota_files"] = "2G"
	r.acc.away = true
	round()
	r.acc.away = false
	round()
	r.must("the server was away: at the next round", r.acc.limit["ann files"] == "2G")
	r.acc.limit = map[string]string{} // its database came from a backup
	r.desk.Settle(t.Context(), true)
	round()
	r.must("given again", r.acc.limit["ann files"] == "2G" && r.acc.limit["bob files"] == "2G")
	r.start(testKey, "")
	n = r.acc.limited
	r.desk.Round(t.Context(), false)
	r.must("kept over a start", r.acc.limited == n)
	_, err := r.come("u-cid", "cid")
	r.must("nobody is kept out for it", err == nil)
}

func TestLimitAtTheFirstVisit(t *testing.T) {
	r := newRig(t)
	r.stand.person["quota_files"] = []string{"5G"}
	code, _ := (&browser{r: r}).signIn()
	r.must("set with the account", code == 200 && r.acc.limit["ann files"] == "5G")
}

func TestShutFirst(t *testing.T) {
	r := newRig(t)
	r.people("ann", "bob", "cid", "dan")
	r.stand.gone["u-dan"] = true
	r.stand.change = func(c map[string]any) { c["quota_files"] = "5G" }
	r.desk.Round(t.Context(), false)
	r.must("who has left is shut before anybody's limit is looked at", len(r.acc.did) == 4 && r.acc.did[0] == "shut dan")

	r = newRig(t)
	r.people("ann")
	r.desk.Limits = false
	r.stand.change = func(c map[string]any) { c["quota_files"] = "5G" }
	r.desk.Round(t.Context(), false)
	r.must("a provider that was not asked for limits sets none", r.acc.limited == 0)
}

func TestShutEverywhere(t *testing.T) {
	r := newRig(t)
	r.people("ann", "bob", "cid")
	round := func() { r.desk.Round(t.Context(), false) }
	round()
	r.must("nobody shut, nowhere to go", len(r.acc.every) == 0)
	r.stand.gone["u-ann"] = true
	round()
	round()
	r.must("at each round", len(r.acc.every) == 2 && slices.Equal(r.acc.every[1], []string{"ann"}))
	r.desk.Operate(t.Context(), "off", "bob", "")
	r.must("at once by the operator's word", len(r.acc.every) == 3 && slices.Equal(r.acc.every[2], []string{"ann", "bob"}))
	for _, p := range r.desk.People.All() {
		if p.Shut != "" {
			p.ShutAt = p.ShutAt.Add(-4 * time.Hour)
			r.desk.People.Put(p)
		}
	}
	round()
	r.must("for as long as a node remembers", len(r.acc.every) == 3)
	r.desk.Settle(t.Context(), true)
	r.must("told again after a connection it is no new shutting", time.Since(r.desk.People.ByName("ann").ShutAt) > 3*time.Hour)
}
