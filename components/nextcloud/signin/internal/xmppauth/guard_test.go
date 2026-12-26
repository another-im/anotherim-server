package xmppauth

import (
	"context"
	"errors"
	"fmt"
	"net/netip"
	"runtime"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// guardRig is a guard over accounts whose password is "right-<name>", with
// a clock moved by hand.
type guardRig struct {
	*Guard
	t     *testing.T
	now   time.Time
	asked atomic.Int64
	down  bool
	vague bool
	slow  time.Duration // how long the server takes
}

func newRig(t *testing.T, change func(*GuardConfig)) *guardRig {
	r := &guardRig{t: t, now: time.Unix(1_800_000_000, 0)}
	cfg := GuardConfig{Domain: "home.test", Cache: 5 * time.Minute, Now: func() time.Time { return r.now }}
	if change != nil {
		change(&cfg)
	}
	r.Guard = NewGuard(cfg, func(_ context.Context, name, password string) (Answer, error) {
		r.asked.Add(1)
		time.Sleep(r.slow)
		switch {
		case r.down:
			return CannotTell, errors.New("down")
		case r.vague:
			return CannotTell, errors.Join(errUnseen, errors.New("a node is away"))
		case password == "right-"+name:
			return Yes, nil
		}
		return No, ErrWrong
	})
	return r
}

// try expects an answer, and whether the server was asked for it.
func (r *guardRig) try(name, password, ip string, want Answer, asked bool) {
	r.t.Helper()
	before := r.asked.Load()
	got, err := r.Check(r.t.Context(), name+"@home.test", password, netip.MustParseAddr(ip))
	if got != want || (r.asked.Load() != before) != asked {
		r.t.Errorf("%s from %s: %v (%v), asked %v; want %v, asked %v",
			name, ip, got, err, r.asked.Load() != before, want, asked)
	}
}

// wrong makes n different wrong tries.
func (r *guardRig) wrong(n int, name, ip string) {
	r.t.Helper()
	for i := range n {
		r.try(name, fmt.Sprintf("wrong %s %d", ip, i), ip, No, true)
	}
}

func TestAddressBound(t *testing.T) {
	r := newRig(t, nil)
	for i := range 10 { // over ten accounts: the address counts, not the account
		r.wrong(1, fmt.Sprintf("u%d", i), "192.0.2.1")
	}
	r.try("ann", "right-ann", "192.0.2.1", No, false)
	r.try("ann", "right-ann", "192.0.2.2", Yes, true)
	// Refused tries do not lengthen it.
	r.now = r.now.Add(59 * time.Minute)
	r.try("bob", "right-bob", "192.0.2.1", No, false)
	r.now = r.now.Add(2 * time.Minute)
	r.try("bob", "right-bob", "192.0.2.1", Yes, true)
}

func TestAddressBoundIPv6(t *testing.T) {
	r := newRig(t, nil)
	r.wrong(9, "ann", "2001:db8::1")
	r.wrong(1, "ann", "2001:db8::2")
	r.try("bob", "right-bob", "2001:db8::3", No, false) // the same /64 is one address
	r.try("bob", "right-bob", "2001:db8:0:1::3", Yes, true)

	r.wrong(10, "cat", "192.0.2.9")
	r.try("cat", "right-cat", "::ffff:192.0.2.9", No, false)
}

// Somebody with an account here must not clear the count with it.
func TestOwnSignInClearsNothing(t *testing.T) {
	r := newRig(t, nil)
	for i := range 10 {
		r.try("mallory", "right-mallory", "192.0.2.1", Yes, i == 0)
		r.try("ann", fmt.Sprint("x", i), "192.0.2.1", No, true)
	}
	r.try("ann", "right-ann", "192.0.2.1", No, false)
	// But mallory, who has signed in from there, is judged by mallory's own tries.
	r.try("mallory", "right-mallory", "192.0.2.1", Yes, false)
}

func TestAccountBound(t *testing.T) {
	r := newRig(t, nil)
	r.try("ann", "right-ann", "198.51.100.1", Yes, true) // ann's home
	r.now = r.now.Add(time.Hour)
	r.wrong(10, "ann", "192.0.2.1")
	r.wrong(10, "ann", "192.0.2.2")

	// A network that tried already gets nothing more.
	r.try("ann", "a new one", "192.0.2.3", No, false)
	// Home is never held by it.
	r.try("ann", "right-ann", "198.51.100.1", Yes, true)
	r.now = r.now.Add(10 * time.Minute) // out of the cache
	// A network without a wrong try gets one try, and no second.
	r.try("ann", "guess", "203.0.113.1", No, true)
	r.try("ann", "guess 2", "203.0.113.2", No, false)
	// So ann gets in from a new place.
	r.try("ann", "right-ann", "203.0.114.1", Yes, true)
	// Others are not touched.
	r.try("bob", "right-bob", "192.0.2.3", Yes, true)
}

func TestAccountCeiling(t *testing.T) {
	r := newRig(t, nil)
	r.try("ann", "right-ann", "198.51.100.1", Yes, true)
	r.now = r.now.Add(6 * time.Minute)
	for i := range 100 {
		r.wrong(1, "ann", fmt.Sprintf("10.0.%d.1", i))
	}
	r.try("ann", "right-ann", "10.1.0.1", No, false)
	r.try("ann", "right-ann", "198.51.100.1", Yes, true)
	r.now = r.now.Add(61 * time.Minute)
	r.try("ann", "right-ann", "10.1.0.1", Yes, true)
}

// A phone left with the old password asks for ever; it is one guess.
func TestSameWrongPasswordCountsOnce(t *testing.T) {
	r := newRig(t, nil)
	r.try("ann", "old", "192.0.2.1", No, true)
	for range 50 {
		r.try("ann", "old", "192.0.2.1", No, false)
	}
	for range 30 {
		r.now = r.now.Add(61 * time.Second) // it may have become right
		r.try("ann", "old", "192.0.2.1", No, true)
	}
	r.try("ann", "right-ann", "192.0.2.1", Yes, true)
}

// The same wrong password at many accounts is many guesses.
func TestSprayCounts(t *testing.T) {
	r := newRig(t, nil)
	for i := range 10 {
		r.try(fmt.Sprintf("u%d", i), "summer", "192.0.2.1", No, true)
	}
	r.try("ann", "summer", "192.0.2.1", No, false)
}

func TestCache(t *testing.T) {
	r := newRig(t, nil)
	r.try("ann", "right-ann", "192.0.2.1", Yes, true)
	r.try("ann", "right-ann", "192.0.2.1", Yes, false)
	r.try("ANN", "right-ann", "198.51.100.1", Yes, false)
	r.try("ann", "other", "192.0.2.1", No, true) // the cache says yes, never no
	r.try("bob", "right-ann", "192.0.2.1", No, true)
	r.now = r.now.Add(5 * time.Minute)
	r.try("ann", "right-ann", "192.0.2.1", Yes, true)

	r = newRig(t, func(c *GuardConfig) { c.Cache = 0 })
	r.try("ann", "right-ann", "192.0.2.1", Yes, true)
	r.try("ann", "right-ann", "192.0.2.1", Yes, true)
}

// A full address may not go on guessing against the cache.
// A node is away and the others refuse the name unseen: no answer, which
// counts against nobody, but many in a minute no longer reach the server.
func TestVague(t *testing.T) {
	r := newRig(t, nil)
	r.try("ann", "right-ann", "198.51.100.1", Yes, true)
	r.vague = true
	for i := range 10 {
		r.try(fmt.Sprintf("nobody%d", i), "x", "198.51.100.1", CannotTell, true)
	}
	r.try("nobody10", "x", "198.51.100.1", CannotTell, false)
	r.try("cat", "right-cat", "198.51.100.1", CannotTell, false)
	r.try("ann", "other-ann", "198.51.100.1", CannotTell, true) // known there
	r.try("cat", "right-cat", "198.51.100.2", CannotTell, true) // another address
	r.vague = false
	r.now = r.now.Add(time.Minute)
	r.try("cat", "right-cat", "198.51.100.1", Yes, true) // nobody is shut out by it
	r.down = true
	for i := range 30 { // a server that is away altogether is not this
		r.try(fmt.Sprintf("eve%d", i), "x", "198.51.100.3", CannotTell, true)
	}
}

// Somebody shut out: the remembered password is worth nothing at once.
func TestForget(t *testing.T) {
	r := newRig(t, nil)
	r.try("ann", "right-ann", "198.51.100.1", Yes, true)
	r.try("ann", "right-ann", "198.51.100.1", Yes, false)
	r.Forget("ann")
	r.Forget("nobody")
	r.try("ann", "right-ann", "198.51.100.1", Yes, true)
}

func TestCacheIsBehindTheBounds(t *testing.T) {
	r := newRig(t, nil)
	r.wrong(10, "bob", "192.0.2.1")
	r.try("ann", "right-ann", "198.51.100.1", Yes, true)
	r.try("ann", "right-ann", "192.0.2.1", No, false)
}

func TestCannotTellIsNotKept(t *testing.T) {
	r := newRig(t, nil)
	r.down = true
	for i := range 30 {
		r.try("ann", fmt.Sprint("x", i), "192.0.2.1", CannotTell, true)
	}
	r.down = false
	r.try("ann", "right-ann", "192.0.2.1", Yes, true)
}

func TestRefusedBeforeAnything(t *testing.T) {
	r := newRig(t, nil)
	for _, c := range []struct {
		address, password string
		client            netip.Addr
		want              Answer
		err               error
	}{
		{"ann@example.org", "x", netip.MustParseAddr("192.0.2.1"), No, ErrName},
		{"ann@home.test", "a\x00", netip.MustParseAddr("192.0.2.1"), No, ErrPassword},
		// Without the address all the world would share one count.
		{"ann@home.test", "right-ann", netip.Addr{}, CannotTell, ErrNoAddress},
	} {
		got, err := r.Check(t.Context(), c.address, c.password, c.client)
		if got != c.want || !errors.Is(err, c.err) {
			t.Errorf("%s: %v, %v", c.address, got, err)
		}
	}
	if r.asked.Load() != 0 {
		t.Error("the server was asked")
	}
}

// Tries at the same moment do not slip past the count.
func TestParallelWrong(t *testing.T) {
	r := newRig(t, nil)
	r.slow = 10 * time.Millisecond // so that they overlap
	var wg sync.WaitGroup
	for i := range 100 {
		wg.Go(func() {
			got, _ := r.Check(t.Context(), "ann@home.test", fmt.Sprint("x", i), netip.MustParseAddr("192.0.2.1"))
			if got != No {
				t.Errorf("%v", got)
			}
		})
	}
	wg.Wait()
	if n := r.asked.Load(); n != 10 {
		t.Errorf("asked %d times", n)
	}
}

// An office behind one address that comes back all at once waits its turn;
// nobody is told "no".
func TestParallelRight(t *testing.T) {
	r := newRig(t, nil)
	r.slow = 10 * time.Millisecond // so that they overlap
	var wg sync.WaitGroup
	for i := range 90 {
		wg.Go(func() {
			name := fmt.Sprintf("u%d", i/3) // three programs each
			if got, err := r.Check(t.Context(), name+"@home.test", "right-"+name, netip.MustParseAddr("192.0.2.1")); got != Yes {
				t.Errorf("%s: %v, %v", name, got, err)
			}
		})
	}
	wg.Wait()
	if n := r.asked.Load(); n != 30 {
		t.Errorf("asked %d times", n)
	}
}

func TestWaitEnds(t *testing.T) {
	hold := make(chan struct{})
	started := make(chan struct{})
	g := NewGuard(GuardConfig{Domain: "home.test"}, func(context.Context, string, string) (Answer, error) {
		close(started)
		<-hold
		return Yes, nil
	})
	ip := netip.MustParseAddr("192.0.2.1")
	done := make(chan struct{})
	go func() {
		defer close(done)
		g.Check(context.Background(), "ann@home.test", "x", ip)
	}()
	<-started
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Millisecond)
	defer cancel()
	if got, err := g.Check(ctx, "ann@home.test", "x", ip); got != CannotTell || !errors.Is(err, context.DeadlineExceeded) {
		t.Errorf("%v, %v", got, err)
	}
	close(hold)
	<-done
}

// strangers fill the memory: who signed in from a place before still does
func TestKnownPlaceWhenFull(t *testing.T) {
	r := newRig(t, func(c *GuardConfig) { c.MaxEntries = 50; c.Cache = time.Nanosecond })
	r.try("ann", "right-ann", "192.0.2.1", Yes, true)
	r.now = r.now.Add(time.Second)
	for i := range 50 {
		r.Check(t.Context(), fmt.Sprintf("u%d@home.test", i), "wrong", netip.AddrFrom4([4]byte{10, 0, byte(i), 1}))
	}
	r.try("bob", "right-bob", "192.0.2.9", CannotTell, false)
	r.try("ann", "right-ann", "192.0.2.1", Yes, true)
	r.try("ann", "wrong", "192.0.2.1", No, true)
}

// what a full memory takes: compose.yaml's mem_limit stands on it
func TestMemoryWhenFull(t *testing.T) {
	r := newRig(t, nil)
	for i := range 100_000 {
		r.Check(t.Context(), fmt.Sprintf("name%d@home.test", i), "wrong", netip.AddrFrom4([4]byte{10, byte(i >> 16), byte(i >> 8), byte(i)}))
	}
	r.try("ann", "right-ann", "192.0.2.1", CannotTell, false)
	var m runtime.MemStats
	runtime.GC()
	runtime.ReadMemStats(&m)
	t.Logf("%d MB in use", m.HeapAlloc>>20)
	if m.HeapAlloc > 100<<20 {
		t.Errorf("a full memory takes %d MB", m.HeapAlloc>>20)
	}
	runtime.KeepAlive(r)
}

func TestMemoryIsGivenBack(t *testing.T) {
	r := newRig(t, func(c *GuardConfig) { c.MaxEntries = 50 })
	for i := range 50 {
		r.wrong(1, fmt.Sprintf("u%d", i), fmt.Sprintf("10.0.%d.1", i))
	}
	r.try("ann", "right-ann", "192.0.2.1", CannotTell, false) // full: no yes, no no
	r.now = r.now.Add(61 * time.Minute)
	r.try("ann", "right-ann", "192.0.2.1", Yes, true)
	if len(r.addrs) != 0 || len(r.accounts) != 1 {
		t.Errorf("%d addresses, %d accounts kept", len(r.addrs), len(r.accounts))
	}
	r.now = r.now.Add(31 * 24 * time.Hour)
	r.try("bob", "right-bob", "192.0.2.1", Yes, true)
	if len(r.accounts) != 1 {
		t.Errorf("%d accounts kept", len(r.accounts))
	}
}
