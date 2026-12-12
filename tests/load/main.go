// The load driver of `make test-load` (tests/load.sh): N clients log in to
// the given c2s targets (direct TLS, 5223; several: round robin), each by
// RFC 6120 SASL with SCRAM-SHA-256, a resource bind and an initial
// presence, no stream management, no carbons; logins at most -rate a
// second. Then for -duration each sends a chat message every -interval
// seconds to another random client, its send time in the body, and the
// receivers measure the latency. Bounded: at most 10000 clients and 300
// seconds of messages, a watchdog ends the run whatever happens, and every
// stream is closed at the end. Accounts are <prefix><i>@domain with the
// password pw<i>, i from -first (tests/load.sh registers them).
package main

import (
	"bufio"
	"crypto/hmac"
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"encoding/base64"
	"errors"
	"flag"
	"fmt"
	"math"
	mrand "math/rand/v2"
	"net"
	"os"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	maxClients  = 10000
	maxDuration = 300 * time.Second
	nsSASL      = "urn:ietf:params:xml:ns:xmpp-sasl"
	nsBind      = "urn:ietf:params:xml:ns:xmpp-bind"
)

var (
	targets  = flag.String("targets", "localhost:5223", "c2s direct-TLS host:port list, comma separated (round robin)")
	domain   = flag.String("domain", "load.test", "the XMPP domain")
	clients  = flag.Int("n", 2000, "clients (at most 10000)")
	first    = flag.Int("first", 1, "the first account's number")
	prefix   = flag.String("prefix", "load", "account name prefix")
	rate     = flag.Float64("rate", 100, "logins started per second")
	duration = flag.Duration("duration", 60*time.Second, "message phase (at most 300s)")
	interval = flag.Duration("interval", 10*time.Second, "each client's message interval")
	drain    = flag.Duration("drain", 10*time.Second, "wait for messages in flight after the phase")
)

type stats struct {
	loginOK, loginFail, sent, sendErr, recv, disconnects atomic.Int64
	mu                                                   sync.Mutex
	lat, loginLat                                        []time.Duration
	failures                                             map[string]int
}

var st = stats{failures: map[string]int{}}

func (s *stats) fail(err error) {
	s.loginFail.Add(1)
	msg := err.Error()
	if len(msg) > 80 {
		msg = msg[:80]
	}
	s.mu.Lock()
	s.failures[msg]++
	s.mu.Unlock()
}

type client struct {
	idx     int
	user    string
	conn    net.Conn
	r       *reader
	wmu     sync.Mutex
	closing atomic.Bool
}

func (c *client) write(s string) error {
	c.wmu.Lock()
	defer c.wmu.Unlock()
	c.conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
	_, err := c.conn.Write([]byte(s))
	return err
}

func streamHeader() string {
	return "<?xml version='1.0'?><stream:stream xmlns='jabber:client' " +
		"xmlns:stream='http://etherx.jabber.org/streams' version='1.0' to='" + *domain + "'>"
}

func login(idx int, addr string) (*client, error) {
	user := *prefix + strconv.Itoa(idx)
	password := "pw" + strconv.Itoa(idx)
	raw, err := net.DialTimeout("tcp", addr, 15*time.Second)
	if err != nil {
		return nil, fmt.Errorf("connect: %w", err)
	}
	conn := tls.Client(raw, &tls.Config{ServerName: *domain, InsecureSkipVerify: true})
	conn.SetDeadline(time.Now().Add(30 * time.Second))
	c := &client{idx: idx, user: user, conn: conn}
	ok := false
	defer func() {
		if !ok {
			conn.Close()
		}
	}()
	if err := conn.Handshake(); err != nil {
		return nil, fmt.Errorf("tls: %w", err)
	}
	c.r = newReader(bufio.NewReaderSize(conn, 8192))
	if err := c.open(); err != nil {
		return nil, err
	}
	feats, err := c.r.next()
	if err != nil {
		return nil, fmt.Errorf("features: %w", err)
	}
	if m := feats.child("mechanisms"); m == nil || !slices.ContainsFunc(m.Children, func(e *elem) bool { return e.Text == "SCRAM-SHA-256" }) {
		return nil, errors.New("no SCRAM-SHA-256 offered")
	}
	// SCRAM-SHA-256 (RFC 5802/7677), no channel binding
	nonce := make([]byte, 18)
	rand.Read(nonce)
	cnonce := base64.StdEncoding.EncodeToString(nonce)
	bare := "n=" + user + ",r=" + cnonce
	c.write("<auth xmlns='" + nsSASL + "' mechanism='SCRAM-SHA-256'>" + b64("n,,"+bare) + "</auth>")
	ch, err := c.r.next()
	if err != nil || ch.Name != "challenge" {
		return nil, fmt.Errorf("sasl challenge: %v %v", err, name(ch))
	}
	sfirst, _ := base64.StdEncoding.DecodeString(ch.Text)
	attrs := scramAttrs(string(sfirst))
	if !strings.HasPrefix(attrs["r"], cnonce) {
		return nil, errors.New("scram: bad server nonce")
	}
	salt, _ := base64.StdEncoding.DecodeString(attrs["s"])
	iter, _ := strconv.Atoi(attrs["i"])
	salted, err := pbkdf2.Key(sha256.New, password, salt, iter, 32)
	if err != nil {
		return nil, err
	}
	clientKey := mac(salted, "Client Key")
	storedKey := sha256.Sum256(clientKey)
	without := "c=biws,r=" + attrs["r"]
	authMsg := bare + "," + string(sfirst) + "," + without
	sig := mac(storedKey[:], authMsg)
	proof := make([]byte, len(clientKey))
	for i := range proof {
		proof[i] = clientKey[i] ^ sig[i]
	}
	c.write("<response xmlns='" + nsSASL + "'>" + b64(without+",p="+base64.StdEncoding.EncodeToString(proof)) + "</response>")
	res, err := c.r.next()
	if err != nil || res.Name != "success" {
		return nil, fmt.Errorf("sasl: %v %v", err, name(res))
	}
	sfinal, _ := base64.StdEncoding.DecodeString(res.Text)
	want := base64.StdEncoding.EncodeToString(mac(mac(salted, "Server Key"), authMsg))
	if scramAttrs(string(sfinal))["v"] != want {
		return nil, errors.New("scram: bad server signature")
	}
	if err := c.open(); err != nil {
		return nil, err
	}
	if _, err := c.r.next(); err != nil {
		return nil, fmt.Errorf("features after sasl: %w", err)
	}
	c.write("<iq type='set' id='bind'><bind xmlns='" + nsBind + "'><resource>load</resource></bind></iq>")
	b, err := c.r.next()
	if err != nil || b.Name != "iq" || b.attr("type") != "result" {
		return nil, fmt.Errorf("bind: %v %v", err, name(b))
	}
	if err := c.write("<presence/>"); err != nil {
		return nil, err
	}
	conn.SetDeadline(time.Time{})
	ok = true
	return c, nil
}

// open: a stream header out, the server's in
func (c *client) open() error {
	if err := c.write(streamHeader()); err != nil {
		return err
	}
	if err := c.r.header(); err != nil {
		return fmt.Errorf("stream header: %w", err)
	}
	return nil
}

func scramAttrs(s string) map[string]string {
	m := map[string]string{}
	for _, kv := range strings.Split(s, ",") {
		if k, v, ok := strings.Cut(kv, "="); ok {
			m[k] = v
		}
	}
	return m
}

func mac(key []byte, msg string) []byte {
	h := hmac.New(sha256.New, key)
	h.Write([]byte(msg))
	return h.Sum(nil)
}

func b64(s string) string { return base64.StdEncoding.EncodeToString([]byte(s)) }

func name(e *elem) string {
	if e == nil {
		return "<none>"
	}
	return "<" + e.Name + " " + strings.TrimSpace(e.Text) + ">"
}

// run: the stanzas of a logged-in stream until it ends: the load's
// messages timed, iq gets answered (mod_ping kills a session that does not)
func (c *client) run() {
	for {
		e, err := c.r.next()
		if err != nil {
			if !c.closing.Load() {
				st.disconnects.Add(1)
			}
			return
		}
		switch e.Name {
		case "message":
			if b := e.child("body"); b != nil && strings.HasPrefix(b.Text, "lt ") {
				if ns, err := strconv.ParseInt(b.Text[3:], 10, 64); err == nil {
					d := time.Since(time.Unix(0, ns))
					st.recv.Add(1)
					st.mu.Lock()
					st.lat = append(st.lat, d)
					st.mu.Unlock()
				}
			}
		case "iq":
			if t := e.attr("type"); t == "get" || t == "set" {
				id, from := xmlAttr(e.attr("id")), xmlAttr(e.attr("from"))
				if e.child("ping") != nil {
					c.write("<iq type='result' id='" + id + "' to='" + from + "'/>")
				} else {
					c.write("<iq type='error' id='" + id + "' to='" + from + "'><error type='cancel'>" +
						"<service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>")
				}
			}
		}
	}
}

func xmlAttr(s string) string {
	return strings.NewReplacer("&", "&amp;", "'", "&apos;", "<", "&lt;").Replace(s)
}

func pct(d []time.Duration, p float64) time.Duration {
	if len(d) == 0 {
		return 0
	}
	i := int(math.Ceil(p/100*float64(len(d)))) - 1
	return d[max(i, 0)]
}

func ms(d time.Duration) string {
	return strconv.FormatFloat(float64(d.Microseconds())/1000, 'f', 1, 64)
}

func report(phase string, loginTime, msgTime time.Duration, online int) {
	st.mu.Lock()
	defer st.mu.Unlock()
	lat := slices.Clone(st.lat)
	slices.Sort(lat)
	ll := slices.Clone(st.loginLat)
	slices.Sort(ll)
	ok := st.loginOK.Load()
	fmt.Printf("phase              %s\n", phase)
	fmt.Printf("clients            %d over %s\n", *clients, *targets)
	fmt.Printf("logins ok/failed   %d / %d in %.1f s = %.1f logins/s\n", ok, st.loginFail.Load(), loginTime.Seconds(), float64(ok)/math.Max(loginTime.Seconds(), 0.001))
	fmt.Printf("login time         p50 %s  p95 %s  p99 %s  max %s ms\n", ms(pct(ll, 50)), ms(pct(ll, 95)), ms(pct(ll, 99)), ms(pct(ll, 100)))
	for m, n := range st.failures {
		fmt.Printf("login failure      %d x %s\n", n, m)
	}
	sent, recv := st.sent.Load(), st.recv.Load()
	fmt.Printf("messages           sent %d, received %d, lost %d, send errors %d\n", sent, recv, sent-recv, st.sendErr.Load())
	fmt.Printf("message rate       %.1f msgs/s sent over %.1f s\n", float64(sent)/math.Max(msgTime.Seconds(), 0.001), msgTime.Seconds())
	fmt.Printf("latency            p50 %s  p95 %s  p99 %s  max %s ms\n", ms(pct(lat, 50)), ms(pct(lat, 95)), ms(pct(lat, 99)), ms(pct(lat, 100)))
	fmt.Printf("disconnects        %d (streams the server ended before the close)\n", st.disconnects.Load())
	fmt.Printf("online at the end  %d\n", online)
}

func main() {
	flag.Parse()
	if *clients < 2 || *clients > maxClients {
		fmt.Fprintf(os.Stderr, "-n: 2..%d\n", maxClients)
		os.Exit(2)
	}
	if *duration <= 0 || *duration > maxDuration || *interval < time.Second || *rate <= 0 || *drain > time.Minute {
		fmt.Fprintln(os.Stderr, "-duration 1s..300s, -interval >= 1s, -rate > 0, -drain <= 60s")
		os.Exit(2)
	}
	addrs := strings.Split(*targets, ",")
	start := time.Now()
	var loginTime, msgTime time.Duration
	phase := "login"
	// the watchdog: the ramp at its rate with a minute of slack, the
	// message phase, the drain and half a minute for the close
	limit := time.Duration(float64(*clients)/(*rate)*float64(time.Second)) + time.Minute + *duration + *drain + 30*time.Second
	time.AfterFunc(limit, func() {
		fmt.Printf("WATCHDOG: the run passed %s, ended\n", limit.Round(time.Second))
		report(phase+" (cut by the watchdog)", loginTime, msgTime, -1)
		os.Exit(3)
	})

	var mu sync.Mutex
	var live []*client
	var wg sync.WaitGroup
	tick := time.NewTicker(time.Duration(float64(time.Second) / *rate))
	for i := 0; i < *clients; i++ {
		<-tick.C
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			t0 := time.Now()
			c, err := login(*first+i, addrs[i%len(addrs)])
			if err != nil {
				st.fail(err)
				return
			}
			st.loginOK.Add(1)
			st.mu.Lock()
			st.loginLat = append(st.loginLat, time.Since(t0))
			st.mu.Unlock()
			mu.Lock()
			live = append(live, c)
			mu.Unlock()
			go c.run()
		}(i)
	}
	tick.Stop()
	wg.Wait()
	loginTime = time.Since(start)
	fmt.Printf("ramp done: %d logged in, %d failed, %.1f s\n", st.loginOK.Load(), st.loginFail.Load(), loginTime.Seconds())
	if len(live) < 2 {
		report(phase, loginTime, 0, len(live))
		os.Exit(1)
	}

	phase = "messages"
	t1 := time.Now()
	end := t1.Add(*duration)
	var sw sync.WaitGroup
	for _, c := range live {
		sw.Add(1)
		go func(c *client) {
			defer sw.Done()
			time.Sleep(time.Duration(mrand.Int64N(int64(*interval))))
			for n := 0; time.Now().Before(end); n++ {
				to := live[mrand.IntN(len(live))]
				for to == c {
					to = live[mrand.IntN(len(live))]
				}
				msg := "<message type='chat' id='l" + strconv.Itoa(n) + "' to='" + to.user + "@" + *domain + "'><body>lt " +
					strconv.FormatInt(time.Now().UnixNano(), 10) + "</body></message>"
				if err := c.write(msg); err != nil {
					st.sendErr.Add(1)
					return
				}
				st.sent.Add(1)
				time.Sleep(min(*interval, time.Until(end)))
			}
		}(c)
	}
	sw.Wait()
	msgTime = time.Since(t1)
	phase = "drain"
	for d := time.Now().Add(*drain); time.Now().Before(d) && st.recv.Load() < st.sent.Load(); {
		time.Sleep(100 * time.Millisecond)
	}
	online := len(live) - int(st.disconnects.Load())
	for _, c := range live {
		c.closing.Store(true)
		c.write("</stream:stream>")
		c.conn.Close()
	}
	report("done", loginTime, msgTime, online)
}
