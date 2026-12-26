package xmppauth

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"net/netip"
	"slices"
	"sync"
	"time"
)

var (
	// ErrNoAddress: without the client's address all the world would share
	// one count, and ten wrong tries would shut everybody out.
	ErrNoAddress = errors.New("the mail server did not say the client's address")
	// ErrAddressBound and ErrAccountBound are tries refused unasked.
	ErrAddressBound = errors.New("too many wrong tries from this address")
	ErrAccountBound = errors.New("too many wrong tries for this account")
	// ErrVague: this address has had many answers in the last minute that
	// were no word on the account. It is "later", and nothing is counted.
	ErrVague = errors.New("many names from this address that no node knows, while one is away")
	// ErrFull is a memory full of other people's wrong tries.
	ErrFull = errors.New("too many addresses and accounts with wrong tries")
)

const (
	// ceiling times PerAccount is the most wrong tries an account gets in
	// a window, those of the one-try rule included.
	ceiling = 5
	// repeatFor is how long the same wrong password is answered from
	// memory; after it the server is asked again, since it may have
	// become right.
	repeatFor = time.Minute
	// knownFor and maxKnown bound the places an account signed in from.
	knownFor = 30 * 24 * time.Hour
	maxKnown = 16
)

// GuardConfig is the bounds' settings; a zero is the default named.
type GuardConfig struct {
	Domain     string           // the mail domain, which is the XMPP domain
	PerAddress int              // wrong tries of one client address in a window (10)
	PerAccount int              // wrong tries at one account in a window (20)
	Window     time.Duration    // the window that slides (an hour)
	Cache      time.Duration    // how long a good answer is kept; 0 is not at all
	MaxAsks    int              // checks at the server at one moment (32)
	MaxEntries int              // addresses, and accounts, remembered (100000)
	Now        func() time.Time // the clock (time.Now)
}

// Guard answers for the XMPP server where it can and bounds the guessing
// where it must. The rules, all in memory and gone with the process:
//
//  1. An address (an IPv6 /64 is one) has PerAddress wrong tries a window,
//     over all accounts. A right sign-in clears nothing: else anybody with
//     an account here could guess at the others without end.
//  2. An account has PerAccount wrong tries a window, over all addresses.
//  3. An address the account signed in from in the last 30 days is known to
//     it. Rule 2 never holds a known address, and rule 1 counts there only
//     the tries at that same account. So no stranger shuts a person out of
//     the places they use, not even one behind the same address, unless
//     that one guesses at this very account.
//  4. Where rule 2 is full, a network (IPv4 /24, IPv6 /48) without a wrong
//     try at the account in the window still gets one, up to five times
//     PerAccount in all. So a person in a new place gets in with the right
//     password while somebody guesses from a few networks. Only who has
//     more than about eighty networks, hour after hour, can hold new places
//     out; that is the price of a bound on guessing at all.
//  5. The same wrong password at the same account is one try, however often
//     it comes: it is one guess. So a phone left with the old password
//     does not shut out its owner.
//  6. A refused try is not counted, so the window ends by itself.
//  7. Tries under way count as wrong until they are answered; who would be
//     over a bound because of them waits and is not refused.
//  8. The memory of good answers stands behind the bounds, or it would be a
//     place to guess at.
//  9. While a node of a cluster is away, a name that the others refuse
//     unseen gets no answer (Client.Check), and each such try takes seconds.
//     It may be nobody's name or the owner's with a sick node, so it counts
//     against no one. But after PerAddress of them in a minute the address
//     hears "later" at once, except for an account known there.
//
// Passwords are kept only as an HMAC under a key made at the start.
type Guard struct {
	cfg GuardConfig
	ask func(ctx context.Context, name, password string) (Answer, error)
	key [32]byte

	mu       sync.Mutex
	changed  chan struct{} // closed and made anew when a try ends
	swept    time.Time
	addrs    map[netip.Prefix][]wrongFrom
	vague    map[netip.Prefix][]time.Time // rule 9, of the last minute
	accounts map[string]*account
	pending  []*try
}

type tag [sha256.Size]byte

// wrongFrom is one wrong try of an address.
type wrongFrom struct {
	at      time.Time
	account string
	tag     tag
}

// account is what is remembered of an account.
type account struct {
	wrong     []wrongAt
	known     map[netip.Prefix]time.Time // where it signed in from, and when last
	good      tag
	goodUntil time.Time
}

// wrongAt is one wrong password at an account.
type wrongAt struct {
	at    time.Time // the first time: the window counts from here
	asked time.Time // the last time the server said so
	tag   tag
	net   netip.Prefix // of the first
}

// try is one sign-in under way.
type try struct {
	name  string
	tag   tag
	addr  netip.Prefix // counted as one address
	net   netip.Prefix // counted as one network by rule 4
	known bool
}

// NewGuard puts the bounds before ask, which is Client.Check.
func NewGuard(cfg GuardConfig, ask func(ctx context.Context, name, password string) (Answer, error)) *Guard {
	def := func(v *int, d int) {
		if *v <= 0 {
			*v = d
		}
	}
	def(&cfg.PerAddress, 10)
	def(&cfg.PerAccount, 20)
	def(&cfg.MaxAsks, 32)
	def(&cfg.MaxEntries, 100_000)
	if cfg.Window <= 0 {
		cfg.Window = time.Hour
	}
	if cfg.Now == nil {
		cfg.Now = time.Now
	}
	g := &Guard{
		cfg:      cfg,
		ask:      ask,
		changed:  make(chan struct{}),
		addrs:    make(map[netip.Prefix][]wrongFrom),
		vague:    make(map[netip.Prefix][]time.Time),
		accounts: make(map[string]*account),
	}
	rand.Read(g.key[:]) // never fails (Go 1.24)
	return g
}

// Check answers for the mail address and password a client at the address
// client gave. Every answer but Yes comes with its reason. ctx bounds the
// waiting too, so it needs a deadline.
func (g *Guard) Check(ctx context.Context, address, password string, client netip.Addr) (Answer, error) {
	name, err := PrepareName(address, g.cfg.Domain)
	if err != nil {
		return No, err
	}
	if password, err = PreparePassword(password); err != nil {
		return No, err
	}
	if !client.IsValid() {
		return CannotTell, ErrNoAddress
	}
	client = client.Unmap().WithZone("")
	one, wide := 32, 24
	if client.Is6() {
		one, wide = 64, 48
	}
	t := &try{name: name, tag: g.tag(name, password)}
	t.addr, _ = client.Prefix(one)
	t.net, _ = client.Prefix(wide)

	for {
		g.mu.Lock()
		step, err := g.look(t)
		changed := g.changed
		if step == stepAsk {
			g.pending = append(g.pending, t)
		}
		g.mu.Unlock()
		switch step {
		case stepYes:
			return Yes, nil
		case stepNo:
			return No, err
		case stepFull:
			return CannotTell, err
		case stepAsk:
			return g.askFor(ctx, t, password)
		}
		select {
		case <-changed:
		case <-ctx.Done():
			return CannotTell, fmt.Errorf("waiting for other sign-ins: %w", ctx.Err())
		}
	}
}

// Forget drops the good password remembered for name (as PrepareName makes
// it): the server is asked about the next one.
func (g *Guard) Forget(name string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if acc := g.accounts[name]; acc != nil {
		acc.good, acc.goodUntil = tag{}, time.Time{}
	}
}

func (g *Guard) tag(name, password string) (t tag) {
	m := hmac.New(sha256.New, g.key[:])
	io.WriteString(m, name+"\x00"+password) // neither has a NUL
	m.Sum(t[:0])
	return t
}

type step int

const (
	stepWait step = iota
	stepYes
	stepNo
	stepFull
	stepAsk
)

// look says what to do with t now. g.mu is held.
func (g *Guard) look(t *try) (step, error) {
	now := g.cfg.Now()
	g.sweep(now)
	since := now.Add(-g.cfg.Window)
	acc := g.accounts[t.name]
	if acc == nil {
		acc = new(account) // not stored: only an answer makes one
	}
	acc.forget(since)
	t.known = now.Sub(acc.known[t.addr]) < knownFor

	// Rule 1, with rule 3's exception.
	from := g.addrs[t.addr]
	from = slices.DeleteFunc(from, func(w wrongFrom) bool { return !w.at.After(since) })
	if len(from) > 0 {
		g.addrs[t.addr] = from
	} else {
		delete(g.addrs, t.addr)
	}
	wrong := 0
	for _, w := range from {
		if !t.known || w.account == t.name {
			wrong++
		}
	}
	if wrong >= g.cfg.PerAddress {
		return stepNo, ErrAddressBound
	}

	// Rules 2 and 4.
	limit := g.cfg.PerAccount
	onlyClean := !t.known && len(acc.wrong) >= limit
	if onlyClean {
		limit *= ceiling
		if len(acc.wrong) >= limit ||
			slices.ContainsFunc(acc.wrong, func(w wrongAt) bool { return w.net == t.net }) {
			return stepNo, ErrAccountBound
		}
	}

	// Within the bounds: what is known already.
	if hmac.Equal(acc.good[:], t.tag[:]) && now.Before(acc.goodUntil) {
		acc.know(t.addr, now)
		return stepYes, nil
	}
	i := slices.IndexFunc(acc.wrong, func(w wrongAt) bool { return w.tag == t.tag })
	if i >= 0 && now.Sub(acc.wrong[i].asked) < repeatFor {
		if !g.room(t) {
			return stepFull, ErrFull
		}
		g.blame(t, now)
		return stepNo, ErrWrong
	}

	// Rule 9.
	if !t.known {
		recent := 0
		for _, at := range g.vague[t.addr] {
			if now.Sub(at) < time.Minute {
				recent++
			}
		}
		if recent >= g.cfg.PerAddress {
			return stepFull, ErrVague
		}
	}

	// Rule 7.
	if len(g.pending) >= g.cfg.MaxAsks {
		return stepWait, nil
	}
	atAccount := len(acc.wrong)
	for _, p := range g.pending {
		sameName := p.name == t.name
		if sameName && (p.tag == t.tag || onlyClean && p.net == t.net) {
			return stepWait, nil
		}
		if p.addr == t.addr && (!t.known || sameName) {
			wrong++
		}
		if sameName && !p.known {
			atAccount++
		}
	}
	if wrong >= g.cfg.PerAddress || !t.known && atAccount >= limit {
		return stepWait, nil
	}
	if !g.room(t) {
		return stepFull, ErrFull
	}
	return stepAsk, nil
}

// room says whether t's outcome can be remembered. A known place always has
// room, so that strangers who fill the memory do not shut people out.
func (g *Guard) room(t *try) bool {
	if t.known {
		return true
	}
	_, okAddr := g.addrs[t.addr]
	_, okAcc := g.accounts[t.name]
	return (okAddr || len(g.addrs) < g.cfg.MaxEntries) &&
		(okAcc || len(g.accounts) < g.cfg.MaxEntries)
}

// askFor asks the server for t, which is among the pending.
func (g *Guard) askFor(ctx context.Context, t *try, password string) (answer Answer, err error) {
	defer func() { // also when ask panics: t must not stay pending
		g.mu.Lock()
		defer g.mu.Unlock()
		g.pending = slices.DeleteFunc(g.pending, func(p *try) bool { return p == t })
		g.record(t, answer)
		if answer == CannotTell && errors.Is(err, errUnseen) && len(g.vague) < g.cfg.MaxEntries {
			g.vague[t.addr] = append(g.vague[t.addr], g.cfg.Now())
		}
		close(g.changed)
		g.changed = make(chan struct{})
	}()
	return g.ask(ctx, t.name, password)
}

// record remembers the server's answer. g.mu is held.
func (g *Guard) record(t *try, answer Answer) {
	if answer == CannotTell {
		return
	}
	now := g.cfg.Now()
	acc := g.accounts[t.name]
	if acc == nil {
		acc = new(account)
		g.accounts[t.name] = acc
	}
	i := slices.IndexFunc(acc.wrong, func(w wrongAt) bool { return w.tag == t.tag })
	if answer == Yes {
		if i >= 0 { // the password was set in the meantime
			acc.wrong = slices.Delete(acc.wrong, i, i+1)
		}
		acc.know(t.addr, now)
		if g.cfg.Cache > 0 {
			acc.good, acc.goodUntil = t.tag, now.Add(g.cfg.Cache)
		}
		return
	}
	if i >= 0 {
		acc.wrong[i].asked = now
	} else {
		acc.wrong = append(acc.wrong, wrongAt{at: now, asked: now, tag: t.tag, net: t.net})
	}
	g.blame(t, now)
}

// blame counts a wrong try for its address, the same one only once.
func (g *Guard) blame(t *try, now time.Time) {
	from := g.addrs[t.addr]
	if !slices.ContainsFunc(from, func(w wrongFrom) bool { return w.tag == t.tag }) {
		g.addrs[t.addr] = append(from, wrongFrom{at: now, account: t.name, tag: t.tag})
	}
}

// know remembers that the account signed in from addr.
func (a *account) know(addr netip.Prefix, now time.Time) {
	if a.known == nil {
		a.known = make(map[netip.Prefix]time.Time)
	}
	a.known[addr] = now
	for len(a.known) > maxKnown {
		oldest := addr
		for p, at := range a.known {
			if at.Before(a.known[oldest]) {
				oldest = p
			}
		}
		delete(a.known, oldest)
	}
}

// forget drops the wrong tries that are out of the window.
func (a *account) forget(since time.Time) {
	a.wrong = slices.DeleteFunc(a.wrong, func(w wrongAt) bool { return !w.at.After(since) })
}

// sweep gives memory back, once a minute. g.mu is held.
func (g *Guard) sweep(now time.Time) {
	if now.Sub(g.swept) < time.Minute {
		return
	}
	g.swept = now
	since := now.Add(-g.cfg.Window)
	for p, from := range g.addrs {
		if !from[len(from)-1].at.After(since) { // the last is the newest
			delete(g.addrs, p)
		}
	}
	for p, at := range g.vague {
		if now.Sub(at[len(at)-1]) >= time.Minute {
			delete(g.vague, p)
		}
	}
	for name, a := range g.accounts {
		a.forget(since)
		for p, at := range a.known {
			if now.Sub(at) >= knownFor {
				delete(a.known, p)
			}
		}
		if len(a.wrong) == 0 && len(a.known) == 0 {
			delete(g.accounts, name)
		}
	}
}
