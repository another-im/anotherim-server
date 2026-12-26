// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/xml"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

// a store of the smallest kind: what a bucket has, and two ways to break it
type fake struct {
	sync.Mutex
	objects map[string][]byte
	mtime   map[string]string
	mod     time.Time
	down    bool
	spoil   func([]byte) []byte // what it keeps in place of what it was given
	deleted []string
	onPut   func(key string) // called while one is on its way in
	made    int              // buckets
	none    bool             // no bucket there
	gone    func(key string) // called when one is deleted
}

func (s *fake) ServeHTTP(a http.ResponseWriter, r *http.Request) {
	s.Lock()
	defer s.Unlock()
	key := strings.TrimPrefix(strings.TrimPrefix(r.URL.Path, "/b"), "/")
	switch {
	case s.down:
		a.WriteHeader(500)
	case !strings.HasPrefix(r.Header.Get("Authorization"), "AWS4-HMAC-SHA256 Credential=k/"):
		a.WriteHeader(403)
	case r.Method == "PUT" && key == "":
		s.none, s.made = false, s.made+1
	case s.none:
		a.WriteHeader(404)
		io.WriteString(a, "<Error><Code>NoSuchBucket</Code></Error>")
	case r.Method == "PUT":
		if s.onPut != nil {
			s.Unlock()
			s.onPut(key)
			s.Lock()
		}
		b, _ := io.ReadAll(r.Body)
		if s.spoil != nil {
			b = s.spoil(b)
		}
		s.objects[key], s.mtime[key] = b, r.Header.Get("X-Amz-Meta-Mtime")
	case r.Method == "DELETE":
		delete(s.objects, key)
		s.deleted = append(s.deleted, key)
		if s.gone != nil {
			s.gone(key)
		}
		a.WriteHeader(204)
	case key == "": // pages of 3
		type c struct {
			Key          string
			Size         int
			LastModified time.Time
		}
		var all []string
		for k := range s.objects {
			all = append(all, k)
		}
		for i := range all {
			for j := i; j > 0 && all[j] < all[j-1]; j-- {
				all[j], all[j-1] = all[j-1], all[j]
			}
		}
		from, _ := strconv.Atoi(r.URL.Query().Get("continuation-token"))
		to := min(from+3, len(all))
		l := struct {
			XMLName               xml.Name `xml:"ListBucketResult"`
			IsTruncated           bool
			NextContinuationToken string
			Contents              []c
		}{IsTruncated: to < len(all), NextContinuationToken: strconv.Itoa(to)}
		for _, k := range all[from:to] {
			l.Contents = append(l.Contents, c{k, len(s.objects[k]), s.mod})
		}
		_ = xml.NewEncoder(a).Encode(l)
	default:
		b, ok := s.objects[key]
		if !ok {
			a.WriteHeader(404)
			return
		}
		a.Header().Set("X-Amz-Meta-Mtime", s.mtime[key])
		http.ServeContent(a, r, "x", time.Time{}, bytes.NewReader(b))
	}
}

type rig struct {
	*work
	t     *testing.T
	fake  *fake
	front *httptest.Server
	asked []*http.Request
}

func setup(t *testing.T, dir string) *rig {
	f := &fake{objects: map[string][]byte{}, mtime: map[string]string{}, mod: time.Now().Add(-2 * time.Hour)}
	st := httptest.NewServer(f)
	t.Cleanup(st.Close)
	r := &rig{t: t, fake: f}
	server := httptest.NewServer(http.HandlerFunc(func(a http.ResponseWriter, q *http.Request) { // as ejabberd
		r.asked = append(r.asked, q)
		p := filepath.Join(dir, strings.TrimPrefix(q.URL.Path, "/files/"))
		switch q.Method {
		case "PUT":
			b, _ := io.ReadAll(q.Body)
			if q.URL.Query().Get("no") != "" {
				a.WriteHeader(403)
				return
			}
			os.MkdirAll(filepath.Dir(p), 0o755)
			os.WriteFile(p, b, 0o644)
			a.WriteHeader(201)
		case "HEAD":
			i, err := os.Stat(p)
			if err != nil {
				a.WriteHeader(404)
				return
			}
			a.Header().Set("Content-Type", "image/png")
			a.Header().Set("Etag", "abc")
			a.Header().Set("Access-Control-Allow-Origin", "*")
			a.Header().Set("Last-Modified", i.ModTime().UTC().Format(http.TimeFormat))
			a.Header().Set("Content-Length", fmt.Sprint(i.Size()))
		default:
			t.Errorf("the server was asked %s", q.Method)
		}
	}))
	t.Cleanup(server.Close)
	u := func(s string) *url.URL { x, _ := url.Parse(s); return x }
	r.work = &work{copies: make(chan string, 100), st: &store{base: u(st.URL), bucket: "b", region: "x", key: "k", secret: "s", http: http.DefaultClient},
		config: &config{server: "ejabberd", dir: dir, public: u("https://upload.test/files/"), backend: u(server.URL), most: 10 << 20,
			settle: 15 * time.Minute, keep: time.Hour, gone: 24 * time.Hour}}
	r.front = httptest.NewServer(newProxy(r.work))
	t.Cleanup(r.front.Close)
	return r
}

func random(n int) []byte { b := make([]byte, n); rand.Read(b); return b }

func (r *rig) file(key string, b []byte, age time.Duration) {
	os.MkdirAll(filepath.Dir(r.path(key)), 0o755)
	if err := os.WriteFile(r.path(key), b, 0o644); err != nil {
		r.t.Fatal(err)
	}
	when := time.Now().Add(-age)
	os.Chtimes(r.path(key), when, when)
}

func (r *rig) kind(key string) kind {
	i, err := os.Stat(r.path(key))
	if err != nil {
		r.t.Fatal(err)
	}
	k, err := r.kindAt(key, r.getID(), i.Size())
	if err != nil {
		r.t.Fatal(err)
	}
	return k
}

func (r *rig) round(want string) {
	r.t.Helper()
	err := r.work.round(context.Background())
	if want == "" && err != nil || want != "" && (err == nil || !strings.Contains(err.Error(), want)) {
		r.t.Fatalf("round: %v, not %q", err, want)
	}
}

func (r *rig) ask(method, path string, body []byte, head ...string) (int, []byte, http.Header) {
	q, _ := http.NewRequest(method, r.front.URL+path, bytes.NewReader(body))
	for i := 0; i+1 < len(head); i += 2 {
		q.Header.Set(head[i], head[i+1])
	}
	a, err := http.DefaultClient.Do(q)
	if err != nil {
		r.t.Fatal(err)
	}
	defer a.Body.Close()
	b, _ := io.ReadAll(a.Body)
	return a.StatusCode, b, a.Header
}

func (r *rig) gets(path string, want []byte) {
	r.t.Helper()
	if code, b, _ := r.ask("GET", path, nil); code != 200 || !bytes.Equal(b, want) {
		r.t.Fatalf("GET %s: %d, %d bytes, the right ones: %v", path, code, len(b), bytes.Equal(b, want))
	}
}

func TestAFileGoesAndComesBack(t *testing.T) {
	r := setup(t, t.TempDir())
	old := random(200 << 10)
	r.file("u/old/a.png", old, 1000*time.Hour)
	r.round("")
	b := random(300 << 10)
	if code, _, _ := r.ask("PUT", "/files/u/r/b%20c.png", b, "X-Forwarded-For", "6.6.6.6", "Host", "evil"); code != 201 {
		t.Fatal(code)
	}
	last := r.asked[len(r.asked)-1]
	if last.Host != "upload.test" || last.Header.Get("X-Forwarded-For") != "" {
		t.Errorf("the server was told %s, %v", last.Host, last.Header)
	}
	key := <-r.copies
	if key != "u/r/b c.png" {
		t.Fatal(key)
	}
	if err := r.copy(context.Background(), key); err != nil {
		t.Fatal(err)
	}
	i, _ := os.Stat(r.path(key))
	r.round("")
	j, _ := os.Stat(r.path(key))
	if r.kind(key) != hollow || i.Size() != j.Size() || !i.ModTime().Equal(j.ModTime()) || blocks(j) > 16<<10 {
		t.Fatalf("hollow %v, %d and %d bytes, %d on the disk", r.kind(key), i.Size(), j.Size(), blocks(j))
	}
	r.gets("/files/u/r/b%20c.png", b)
	r.gets("/files/u/old/a.png", old)
	if _, there := r.fake.objects["u/old/a.png"]; there || r.kind("u/old/a.png") != whole {
		t.Error("a file from before went to the store by itself")
	}
	if code, p, h := r.ask("GET", "/files/u/r/b%20c.png", nil, "Range", "bytes=1000-1999"); code != 206 || !bytes.Equal(p, b[1000:2000]) || h.Get("Content-Range") == "" {
		t.Error("a part:", code, len(p))
	}
	if code, p, h := r.ask("HEAD", "/files/u/r/b%20c.png", nil); code != 200 || len(p) > 0 || h.Get("Content-Length") != fmt.Sprint(len(b)) || h.Get("Etag") != `"abc"` || h.Get("Access-Control-Allow-Origin") != "*" || h.Get("X-Content-Type-Options") != "nosniff" {
		t.Error("HEAD:", code, h)
	}
	if code, _, _ := r.ask("GET", "/files/u/r/b%20c.png", nil, "If-None-Match", `"abc"`); code != 304 {
		t.Error("If-None-Match:", code)
	}
	// away and lost are 503, never zeros; deleted by the server is 404
	r.fake.down = true
	if code, p, _ := r.ask("GET", "/files/u/r/b%20c.png", nil); code != 503 || len(p) > 100 {
		t.Error("the store away:", code, len(p))
	}
	r.gets("/files/u/old/a.png", old)
	r.fake.down = false
	delete(r.fake.objects, key)
	if code, _, _ := r.ask("GET", "/files/u/r/b%20c.png", nil); code != 503 {
		t.Error("the object lost:", code)
	}
	r.round("")
	if s, _ := r.load(); s.Last.Lost != 1 || r.status(func(string, ...any) {}) == nil {
		t.Error("nobody is told of a lost object")
	}
	os.Remove(r.path(key))
	if code, _, _ := r.ask("GET", "/files/u/r/b%20c.png", nil); code != 404 {
		t.Error("deleted:", code)
	}
}

func TestWhatIsRefused(t *testing.T) {
	r := setup(t, t.TempDir())
	r.round("")
	for _, p := range []string{"/", "/files/", "/files/a/b", "/files/a/b/c/d/e", "/files/a/../b/c", "/files/a/%2e%2e/c", "/files/a/b%2fc/d", "/files/.s3uploads/x/state", "/other/a/b/c", "/files/a/%00/c", "/files/a//c"} {
		q, _ := http.NewRequest("PUT", r.front.URL, strings.NewReader("x"))
		q.URL.Path, q.URL.RawPath = "", ""
		q.URL.Opaque = p
		if a, err := http.DefaultTransport.RoundTrip(q); err != nil || a.StatusCode != 404 {
			t.Errorf("PUT %s: %v %v", p, a, err)
		}
	}
	raw := func(s string) string {
		c, err := net.Dial("tcp", strings.TrimPrefix(r.front.URL, "http://"))
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		c.SetDeadline(time.Now().Add(3 * time.Second))
		io.WriteString(c, s)
		b := make([]byte, 12)
		io.ReadFull(c, b)
		return string(b[9:])
	}
	n := len(r.asked)
	if x := raw("PUT /files/a/b/c HTTP/1.1\r\nHost: x\r\nContent-Length: 10485761\r\n\r\n"); x != "413" {
		t.Error("too large:", x)
	}
	if x := raw("PUT /files/a/b/c HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n"); x != "411" {
		t.Error("no length:", x)
	}
	if x := raw("PUT /files/a/b/c HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n"); x != "411" && x != "400" {
		t.Error("two lengths:", x)
	}
	if x := raw("POST /files/a/b/c HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\n\r\n"); x != "405" {
		t.Error("POST:", x)
	}
	if len(r.asked) != n {
		t.Error("the server heard of one of them")
	}
	if code, _, _ := r.ask("PUT", "/files/a/b/c?no=1", []byte("x")); code != 403 || len(r.copies) != 0 {
		t.Error("the server's no:", code)
	}
}

// the mark: nobody can write one, and it outlives a copy that fills the hole
func TestMark(t *testing.T) {
	r := setup(t, t.TempDir())
	r.round("")
	forged := random(100 << 10)
	copy(forged[page:], mark("guess", "u/r/f", int64(len(forged))))
	r.file("u/r/f", forged, time.Hour)
	r.gets("/files/u/r/f", forged)
	r.round("")
	r.round("")
	if !bytes.Equal(r.fake.objects["u/r/f"], forged) || r.kind("u/r/f") != hollow {
		t.Error("a file that looks like a mark is not treated as any other")
	}
	r.gets("/files/u/r/f", forged)
	zeros, _ := os.ReadFile(r.path("u/r/f")) // as a tool writes it that knows no holes and no times
	os.Remove(r.path("u/r/f"))
	r.file("u/r/f", zeros, 0)
	r.gets("/files/u/r/f", forged)
	r.file("u/other/f", zeros, 0) // under another address the mark says nothing
	if r.kind("u/other/f") == hollow {
		t.Error("the mark is not bound to the path")
	}
	// the id not known: nothing is given out that may be zeros
	os.Remove(r.path(own + "/state"))
	r.setID("")
	if code, _, _ := r.ask("GET", "/files/u/r/f", nil); code != 503 {
		t.Error("without the id:", code)
	}
	r.file("u/r/small", mark("x", "y", 1), 0)
	r.gets("/files/u/r/small", mark("x", "y", 1))
}

func TestHollowOnlyWhatTheStoreHas(t *testing.T) {
	r := setup(t, t.TempDir())
	r.round("")
	b := random(100 << 10)
	r.file("u/r/f", b, time.Hour)
	r.fake.spoil = func(b []byte) []byte { c := bytes.Clone(b); c[70000] ^= 1; return c } // same size
	r.round("")
	r.round("")
	if r.kind("u/r/f") != whole {
		t.Fatal("made hollow over a spoiled copy")
	}
	r.fake.spoil = nil
	r.round("") // finds it out and copies again
	f, _ := os.Open(r.path("u/r/f"))
	if err := lock(f, syscall.F_RDLCK); err != nil {
		t.Fatal(err)
	}
	r.round("")
	if r.kind("u/r/f") != whole {
		t.Fatal("made hollow while it was being read")
	}
	f.Close()
	r.file("u/r/new", b, 0) // written to a moment ago, and nobody said that it is whole
	r.round("")
	if r.kind("u/r/f") != hollow {
		t.Error("not made hollow")
	}
	if _, there := r.fake.objects["u/r/new"]; there {
		t.Error("copied while it was coming in")
	}
	r.fake.mod = time.Now()
	r.file("u/r/new", b, time.Hour)
	r.round("")
	r.round("")
	if r.kind("u/r/new") != whole {
		t.Error("hollow before its hour is over")
	}
	// died after the mark, before the hole
	r.fake.mod = time.Now().Add(-2 * time.Hour)
	g, _ := os.OpenFile(r.path("u/r/new"), os.O_RDWR, 0)
	g.WriteAt(mark(r.getID(), "u/r/new", int64(len(b))), page)
	g.Close()
	r.gets("/files/u/r/new", b)
}

func (r *rig) many(n int) {
	for i := range n {
		r.file(fmt.Sprintf("u/r%d/f", i), random(100), time.Hour)
	}
	r.round("")
	r.round("")
}

func (r *rig) later(d time.Duration) { // what is missing has been so for longer
	s, _ := r.load()
	for k := range s.Missing {
		s.Missing[k] -= int64(d / time.Second)
	}
	r.save(s)
}

func TestTheSweep(t *testing.T) {
	dir := t.TempDir()
	r := setup(t, dir)
	r.round("")
	r.many(40)
	if len(r.fake.objects) != 41 {
		t.Fatal(len(r.fake.objects))
	}
	os.RemoveAll(filepath.Join(dir, "u/r1"))
	r.round("")
	r.round("")
	if len(r.fake.deleted) > 0 {
		t.Fatal("deleted at once")
	}
	r.file("u/r2/f", nil, 0)
	os.Remove(r.path("u/r2/f"))
	r.round("")
	r.later(25 * time.Hour)
	r.file("u/r2/f", random(100), time.Hour) // back (a restore): it stays
	r.round("")
	if fmt.Sprint(r.fake.deleted) != "[u/r1/f]" {
		t.Fatal("after a day:", r.fake.deleted)
	}
	// one that comes back while the other is being deleted
	os.RemoveAll(r.path("u/r3"))
	os.RemoveAll(r.path("u/r4"))
	r.round("")
	r.later(25 * time.Hour)
	r.fake.deleted, r.fake.gone = nil, func(key string) {
		r.file(map[string]string{"u/r3/f": "u/r4/f", "u/r4/f": "u/r3/f"}[key], random(100), time.Hour)
	}
	r.round("")
	if r.fake.gone = nil; len(r.fake.deleted) != 1 {
		t.Fatal("no second look:", r.fake.deleted)
	}
	r.fake.deleted = nil
	// half of the directory is gone
	for i := 10; i < 30; i++ {
		os.RemoveAll(filepath.Join(dir, fmt.Sprintf("u/r%d", i)))
	}
	r.round("not here any more")
	r.later(100 * time.Hour)
	r.round("not here any more")
	if len(r.fake.deleted) > 0 {
		t.Fatal("deleted without a word of the operator's")
	}
	if err := r.confirm(func(string, ...any) {}); err != nil {
		t.Fatal(err)
	}
	for _, i := range []int{5, 6, 7, 8, 9, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39} { // what goes missing after the word is not in it
		os.RemoveAll(filepath.Join(dir, fmt.Sprintf("u/r%d", i)))
	}
	r.round("15 of the store's")
	if len(r.fake.deleted) != 20 {
		t.Error("confirmed:", len(r.fake.deleted))
	}
	r.later(100 * time.Hour)
	r.round("15 of the store's")
	if len(r.fake.deleted) != 20 {
		t.Error("deleted without a word for these:", len(r.fake.deleted))
	}
	r.fake.deleted = nil
	// all of it: empty, another's, an unmounted one
	kept := r.fake.objects // the store lost, and there again, empty: it is no new one
	r.fake.objects = map[string][]byte{}
	r.round("not the one these files went to")
	if err := r.take(context.Background(), func(string, ...any) {}); err == nil || len(r.fake.objects) > 0 {
		t.Error("an empty store was taken for ours:", err, len(r.fake.objects))
	}
	r.fake.objects = kept
	saved, _ := os.ReadFile(r.path(own + "/state"))
	os.RemoveAll(dir)
	os.Mkdir(dir, 0o755)
	r.setID("")
	r.round("does not know")
	r.round("does not know")
	os.WriteFile(r.path(own+"/state"), bytes.Replace(saved, []byte(`"ID":"`), []byte(`"ID":"0`), 1), 0o600)
	r.round("not the one these files went to")
	os.RemoveAll(dir)
	if err := r.work.round(context.Background()); err == nil {
		t.Error("no directory, and no error")
	}
	if len(r.fake.deleted) > 0 {
		t.Fatal("an empty directory emptied the bucket")
	}
}

// what cannot be read is not taken for deleted
func TestUnreadable(t *testing.T) {
	if os.Getuid() == 0 {
		t.Skip("root reads everything")
	}
	r := setup(t, t.TempDir())
	r.round("")
	r.many(5)
	os.Chmod(r.path("u/r1"), 0)
	defer os.Chmod(r.path("u/r1"), 0o755)
	r.round("permission denied")
	if s, _ := r.load(); len(s.Missing) > 0 {
		t.Error("missing:", s.Missing)
	}
	// one file that cannot be read holds up none of the others, and its address is in no word of ours
	os.Chmod(r.path("u/r1"), 0o755)
	big := random(100 << 10)
	r.file("u/closed/secretname", big, time.Hour)
	os.Chmod(r.path("u/closed/secretname"), 0)
	r.file("u/zz/f", big, time.Hour)
	os.RemoveAll(r.path("u/r2"))
	r.round("permission denied")
	r.later(25 * time.Hour)
	err := r.work.round(context.Background())
	if err == nil || strings.Contains(err.Error(), "secretname") || !strings.Contains(err.Error(), "1 files") {
		t.Error("what is said:", err)
	}
	if r.kind("u/zz/f") != hollow || fmt.Sprint(r.fake.deleted) != "[u/r2/f]" {
		t.Error("the others were held up:", r.kind("u/zz/f"), r.fake.deleted)
	}
}

func TestOldOnesByTheCommand(t *testing.T) {
	r := setup(t, t.TempDir())
	want := map[string][]byte{}
	for i := range 12 {
		k := fmt.Sprintf("u/o%d/f.png", i)
		want[k] = random(1000 + i*20000)
		r.file(k, want[k], 500*time.Hour)
	}
	r.fake.down = true
	r.round("the store says 500")
	r.file("u/new/f", random(70000), time.Hour) // its copy failed: it is a new one all the same
	r.round("the store says 500")
	r.fake.down = false
	r.round("")
	r.round("")
	if len(r.fake.objects) != 2 || r.kind("u/new/f") != hollow {
		t.Fatal("objects:", len(r.fake.objects))
	}
	var said []string
	say := func(f string, a ...any) { said = append(said, fmt.Sprintf(f, a...)) }
	ctx, cancel := context.WithCancel(context.Background())
	n := 0
	r.fake.spoil = func(b []byte) []byte { // broken off at the fifth
		if n++; n == 5 {
			cancel()
		}
		return b
	}
	if err := r.toS3(ctx, 1<<30, say); err == nil {
		t.Fatal("not broken off")
	}
	r.round("") // a round meanwhile moves none of them
	if len(r.fake.objects) > 8 {
		t.Error("a round moved them:", len(r.fake.objects))
	}
	if err := r.toS3(context.Background(), 1<<30, say); err != nil {
		t.Fatal(err)
	}
	t.Log(strings.Join(said, "\n"))
	if len(r.fake.objects) != 14 {
		t.Error("objects:", len(r.fake.objects))
	}
	for k, b := range want {
		if (len(b) >= least) != (r.kind(k) == hollow) {
			t.Error(k, len(b), r.kind(k))
		}
		r.gets("/files/"+k, b)
	}
	if err := r.off(); err == nil || !strings.Contains(err.Error(), "in the store alone") {
		t.Error("ended with hollow files here:", err)
	}
}

// ended while nothing is hollow, and begun again: what came meanwhile is an old one
func TestOff(t *testing.T) {
	r := setup(t, t.TempDir())
	if err := r.off(); err == nil {
		t.Error("a directory that was never ours, or is not mounted, is taken for one without hollow files")
	}
	if r.hasEnded() {
		t.Error("and it is marked as one that was ours")
	}
	r.round("")
	r.file("u/a/f", random(100), time.Hour)
	r.round("")
	if err := r.off(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(r.path(own)); err == nil {
		t.Error("it left something")
	}
	if err := r.off(); err != nil {
		t.Error("the next node cannot end it:", err)
	}
	// on again: what was deleted meanwhile goes from the store like any other, and what came stays until it is moved
	r.file("u/between/f", random(70000), time.Hour)
	os.RemoveAll(r.path("u/a"))
	first, _ := os.ReadFile(r.path(ended))
	if len(first) != 64 || string(first) != string(r.fake.objects[idKey]) {
		t.Errorf("the end does not say whose bucket it was: %q", first)
	}
	r.round("")
	if _, err := os.Stat(r.path(ended)); err == nil || string(r.fake.objects[idKey]) == string(first) {
		t.Error("begun again, and the last end still counts")
	}
	r.later(25 * time.Hour)
	r.round("")
	if _, there := r.fake.objects["u/between/f"]; there || fmt.Sprint(r.fake.deleted) != "[u/a/f]" {
		t.Error("a file from the time without us went by itself, or a deleted one did not:", r.fake.deleted)
	}
	// the volume as it was at that end, put back later: not today's
	os.RemoveAll(r.path(own))
	os.WriteFile(r.path(ended), first, 0o600)
	r.round("does not know")
	os.RemoveAll(r.path(own))
	if err := r.off(); err == nil {
		t.Error("a directory that lost its state ended well")
	}
}

// broken off before the state was gone, it has not ended
func TestOffBrokenOff(t *testing.T) {
	r := setup(t, t.TempDir())
	r.round("")
	r.file("u/a/f", random(100<<10), time.Hour)
	os.WriteFile(r.path(ended), nil, 0o600)
	r.round("")
	if _, err := os.Stat(r.path(ended)); err == nil {
		t.Error("a round leaves a stale end")
	}
	r.round("")
	os.WriteFile(r.path(ended), nil, 0o600)
	if err := r.off(); r.kind("u/a/f") != hollow || err == nil {
		t.Error("ended with a hollow file:", err)
	}
}

// what anybody can upload: the mark's opening, zeros behind it
func TestUploadedMarks(t *testing.T) {
	r := setup(t, t.TempDir())
	var said []string
	say := func(f string, a ...any) { said = append(said, fmt.Sprintf(f, a...)) }
	ctx := context.Background()
	evil := make([]byte, 100<<10)
	copy(evil[page:], magic)
	r.file("u/evil/secretname", evil, time.Hour)
	r.round("1 files here are hollow")
	if err := r.pass(-1, say); err == nil || !strings.Contains(err.Error(), "COUNT=1") || !strings.Contains(strings.Join(said, "\n"), name("u/evil/secretname")) || strings.Contains(strings.Join(said, "\n"), "secretname") {
		t.Error("what is said:", err, said)
	}
	if err := r.pass(2, say); err == nil {
		t.Error("another number does")
	}
	if err := r.pass(1, say); err != nil {
		t.Fatal(err)
	}
	r.round("")
	r.file("u/r/f", random(100<<10), time.Hour)
	r.round("")
	r.round("")
	if err := r.status(say); err != nil || r.kind("u/r/f") != hollow || r.fake.objects["u/evil/secretname"] != nil {
		t.Error("in the way still:", err)
	}
	if code, _, _ := r.ask("GET", "/files/u/evil/secretname", nil); code != 503 {
		t.Error("given out:", code)
	}
	// one more, S3 on: said, but `take` makes the others known again
	r.file("u/evil2/f", evil, time.Hour)
	r.round("")
	if err := r.status(say); err == nil || !strings.Contains(err.Error(), "`pass`") {
		t.Error("nobody is told:", err)
	}
	os.RemoveAll(r.path("u/r"))
	r.round("")
	r.later(25 * time.Hour)
	if err := r.take(ctx, say); err != nil || r.kind("u/r/f") != hollow {
		t.Error("take is refused:", err)
	}
	// broken off, or failing: a day is left for the next try
	os.RemoveAll(r.path("u/r"))
	r.round("")
	r.later(25 * time.Hour)
	os.WriteFile(r.path("u/r"), nil, 0o644) // no directory can be made there
	if err := r.take(ctx, say); err == nil {
		t.Fatal("it should fail")
	}
	r.round("")
	if len(r.fake.deleted) > 0 {
		t.Error("deleted after a take that failed:", r.fake.deleted)
	}
	// passed over they hinder no end either
	if err := r.pass(1, say); err != nil {
		t.Fatal(err)
	}
	if err := r.off(); err != nil {
		t.Error("off:", err)
	}
}

// the program begins, whatever it cannot read there
func TestBeginsOverUnreadable(t *testing.T) {
	if os.Getuid() == 0 {
		t.Skip("root reads everything")
	}
	r := setup(t, t.TempDir())
	os.Mkdir(r.path("lost+found"), 0)
	defer os.Chmod(r.path("lost+found"), 0o755)
	r.round("")
	os.RemoveAll(r.path(own))
	r.fake.objects = map[string][]byte{}
	r.file("u/closed/f", random(100), time.Hour)
	r.file("u/open/f", random(100), time.Hour)
	os.Chmod(r.path("u/closed"), 0)
	defer os.Chmod(r.path("u/closed"), 0o755)
	r.round("permission denied")
	r.file("u/new/f", random(100), time.Hour)
	r.fake.objects["u/gone/f"] = random(10)
	r.round("permission denied")
	if r.fake.objects["u/new/f"] == nil || r.fake.objects["u/open/f"] != nil {
		t.Error("the new file did not go, or an old one did")
	}
	if err := r.status(func(string, ...any) {}); err == nil || !strings.Contains(err.Error(), "cannot be read") {
		t.Error("status:", err)
	}
	if s, _ := r.load(); len(s.Missing) > 0 {
		t.Error("missing, though not all was seen")
	}
	os.Chmod(r.path("u/closed"), 0o755)
	r.round("")
	if r.fake.objects["u/closed/f"] != nil {
		t.Error("an old file that could not be read then went by itself")
	}
}

func TestTwoNodes(t *testing.T) {
	r := setup(t, t.TempDir())
	r.file("u/old/f", random(70000), time.Hour)
	r.fake.down = true
	r.round("500")
	r.file("u/new/f", random(70000), time.Hour) // its copy failed on the first node
	two := &rig{work: &work{config: r.config, st: r.st, copies: make(chan string, 1)}, t: t, fake: r.fake}
	two.round("500")
	r.fake.down = false
	two.round("")
	r.round("")
	two.round("")
	if len(r.fake.objects) != 2 || r.kind("u/new/f") != hollow || r.kind("u/old/f") != whole {
		t.Error("objects:", len(r.fake.objects), r.kind("u/new/f"), r.kind("u/old/f"))
	}
}

// zeros are nobody's content, whichever bucket is named and whatever was lost here
func TestAnothersBucket(t *testing.T) {
	r := setup(t, t.TempDir())
	r.round("")
	r.file("u/r/f", random(100<<10), time.Hour)
	r.round("")
	r.round("")
	right := r.fake.objects
	say := func(string, ...any) {}
	os.RemoveAll(r.path(own)) // the state lost, the hollow files not
	os.Mkdir(r.path(own), 0o700)
	r.setID("")
	for _, others := range []map[string][]byte{{}, {"u/x/f": random(10)}, {"u/x/f": random(10), idKey: []byte(strings.Repeat("a", 64))}} {
		r.fake.objects = others
		n := len(others)
		if err := r.take(context.Background(), say); err == nil || !strings.Contains(err.Error(), "not the one they went to") {
			t.Fatal("took over a wrong bucket:", err)
		}
		r.work.round(context.Background())
		r.copy(context.Background(), "u/r/f")
		if code, _, _ := r.ask("GET", "/files/u/r/f", nil); code != 503 || len(others) != n {
			t.Errorf("GET %d, the bucket has %d", code, len(others))
		}
	}
	r.fake.objects = right
	if err := r.take(context.Background(), say); err != nil {
		t.Fatal(err)
	}
	r.gets("/files/u/r/f", right["u/r/f"])
	// with an id that says all is well a file like that is not stored either
	zeros := make([]byte, 100<<10)
	copy(zeros[page:], mark("another", "u/z/f", int64(len(zeros))))
	r.file("u/z/f", zeros, time.Hour)
	r.round("")
	if _, there := r.fake.objects["u/z/f"]; there || r.status(say) == nil {
		t.Error("zeros were stored, or nobody is told")
	}
}

// the disk full: the moment hollowing is there for
func TestFullDisk(t *testing.T) {
	inNamespace(t, func(dir string) {
		if err := syscall.Mount("none", dir, "tmpfs", 0, "size=2m"); err != nil {
			t.Skip("NOT MOUNTED:", err)
		}
		defer syscall.Unmount(dir, syscall.MNT_DETACH)
		r := setup(t, dir)
		r.round("")
		b := random(1200 << 10)
		r.file("u/r/f", b, time.Hour)
		r.round("")
		os.WriteFile(filepath.Join(dir, "filler"), make([]byte, 2<<20), 0o600)
		if err := os.WriteFile(filepath.Join(dir, "more"), []byte("x"), 0o600); err == nil {
			t.Fatal("the disk is not full")
		}
		_ = r.work.round(context.Background())
		if r.kind("u/r/f") != hollow {
			t.Fatal("a full disk stays full")
		}
		r.round("")
		r.gets("/files/u/r/f", b)
	})
}

// a file on its way to the store is not made hollow under it
func TestCopyAndHollow(t *testing.T) {
	r := setup(t, t.TempDir())
	r.round("")
	b := random(300 << 10)
	r.file("u/r/f", b, time.Hour)
	if err := r.copy(context.Background(), "u/r/f"); err != nil {
		t.Fatal(err)
	}
	r.fake.onPut = func(string) {
		if err := r.toHollow(context.Background(), r.getID(), "u/r/f"); err != errBusy {
			t.Error("made hollow while it was read for the store:", err)
		}
	}
	if err := r.copy(context.Background(), "u/r/f"); err != nil {
		t.Fatal(err)
	}
	r.fake.onPut = nil
	r.round("")
	if !bytes.Equal(r.fake.objects["u/r/f"], b) || r.kind("u/r/f") != hollow {
		t.Error("the copy is not the file")
	}
}

func TestTakingOver(t *testing.T) {
	r := setup(t, t.TempDir())
	want := map[string][]byte{}
	for i, n := range []int{0, 10, 5000, 70000, 200000} {
		k := fmt.Sprintf("0123/x%d/Ünïcode name+%d %% я.png", i, i)
		want[k] = random(n)
		r.fake.objects[k] = want[k]
	}
	r.fake.objects["not/ours"] = []byte("x")
	r.round("another program put there")
	r.later(100 * time.Hour)
	r.round("another program put there")
	if len(r.fake.deleted) > 0 || len(r.fake.objects) != 6 {
		t.Fatal("touched before it is taken")
	}
	r.fake.spoil = func([]byte) []byte { t.Error("wrote before all was made"); return nil }
	dir := r.path("0123/x1") // one cannot be made
	os.MkdirAll(filepath.Dir(dir), 0o755)
	os.WriteFile(dir, nil, 0o644)
	say := func(f string, a ...any) { t.Logf(f, a...) }
	if err := r.take(context.Background(), say); err == nil {
		t.Fatal("no error")
	}
	r.round("another program put there")
	os.Remove(dir)
	r.fake.spoil = nil
	if err := r.take(context.Background(), say); err != nil {
		t.Fatal(err)
	}
	for k, b := range want {
		r.gets("/files/"+(&url.URL{Path: k}).EscapedPath(), b)
		if (len(b) >= least) != (r.kind(k) == hollow) {
			t.Error(len(b), r.kind(k))
		}
	}
	r.round("")
	r.later(100 * time.Hour)
	r.round("")
	if len(r.fake.deleted) > 0 {
		t.Error("deleted:", r.fake.deleted)
	}
	// the directory lost, and made again from the bucket
	os.RemoveAll(r.dir)
	os.Mkdir(r.dir, 0o755)
	r.setID("")
	r.round("does not know")
	if err := r.take(context.Background(), say); err != nil {
		t.Fatal(err)
	}
	r.round("")
	for k, b := range want {
		r.gets("/files/"+(&url.URL{Path: k}).EscapedPath(), b)
	}
}

func TestBeginningAnew(t *testing.T) {
	r := setup(t, t.TempDir())
	old := random(80 << 10)
	r.file("u/old/f", old, 100*time.Hour)
	r.round("")
	big, small := random(90<<10), random(100)
	r.file("u/big/f", big, time.Hour)
	r.file("u/small/f", small, time.Hour)
	r.round("")
	r.round("")
	var said string
	say := func(f string, a ...any) { said += fmt.Sprintf(f, a...) }
	anew := func(n int, want string) {
		t.Helper()
		err := r.anew(context.Background(), n, say)
		if want == "" && err != nil || want != "" && (err == nil || !strings.Contains(err.Error(), want)) {
			t.Fatalf("anew %d: %v", n, err)
		}
	}
	stays := func() {
		t.Helper()
		if r.kind("u/big/f") != hollow {
			t.Fatal("a file was given up")
		}
	}
	anew(1, "is there, and it is the one")
	kept, id := r.fake.objects, r.getID()
	r.fake.down = true
	anew(1, "500")
	r.fake.down = false
	r.fake.objects = map[string][]byte{"u/x/f": small} // a store that came back in part, or another's
	anew(1, "not empty")
	r.fake.objects, r.fake.none = map[string][]byte{}, true // a slip in the name
	anew(1, "there is no bucket b at http")
	if r.fake.made > 0 {
		t.Error("made a bucket under the wrong name")
	}
	r.fake.none = false
	r.fake.objects = map[string][]byte{}
	anew(-1, "LOST=1")
	anew(7, "LOST=1")
	if stays(); !strings.Contains(said, "1 files") || !strings.Contains(said, "the bucket b at http") {
		t.Error("it does not say how many:", said)
	}
	if len(r.fake.objects) > 0 {
		t.Error("the bucket was written to before the word")
	}
	// another node of the cluster, which has the old id in its memory
	other := &proxy{work: &work{config: r.config, st: r.st}}
	other.setID(id)
	anew(1, "")
	if _, err := os.Stat(r.path("u/big")); err == nil || r.getID() == id || r.getID() == "" {
		t.Error("the lost file is still there, or the id")
	}
	r.gets("/files/u/old/f", old)
	r.gets("/files/u/small/f", small)
	fresh := random(100 << 10)
	r.file("u/fresh/f", fresh, time.Hour)
	r.round("")
	r.round("")
	if r.kind("u/fresh/f") != hollow || r.fake.objects["u/small/f"] == nil || r.fake.objects["u/old/f"] != nil {
		t.Error("the new store is not used as a store is")
	}
	front := httptest.NewServer(newProxy(other.work))
	defer front.Close()
	if a, err := http.Get(front.URL + "/files/u/fresh/f"); err != nil {
		t.Error(err)
	} else if b, _ := io.ReadAll(a.Body); !bytes.Equal(b, fresh) {
		t.Error("a node with the old id gives out something else:", a.StatusCode, len(b))
	}
	r.fake.objects, r.fake.deleted = kept, nil // the old store turns up after all
	r.round("given up with `anew`")
	if len(r.fake.deleted) > 0 {
		t.Error("deleted:", r.fake.deleted)
	}
	if err := r.take(context.Background(), say); err == nil || !strings.Contains(err.Error(), "1 files have gone to the newer store") {
		t.Error("the newer store's file would be lost:", err)
	}
	os.RemoveAll(r.path("u/fresh"))
	if err := r.take(context.Background(), say); err != nil {
		t.Fatal(err)
	}
	r.gets("/files/u/big/f", big)
	r.round("")
	r.gets("/files/u/big/f", big)
}

// `take` puts nothing in the place of a file that is there, however little it takes on the disk
func TestTakeKeepsWhatIsThere(t *testing.T) {
	r := setup(t, t.TempDir())
	r.fake.objects["u/r/f"] = random(200 << 10)
	thin := make([]byte, 200<<10)
	copy(thin, "head")
	copy(thin[150<<10:], "something of its own")
	f, _ := os.Create(filepath.Join(r.dir, "x"))
	f.Truncate(200 << 10)
	f.WriteAt([]byte("head"), 0)
	f.WriteAt([]byte("something of its own"), 150<<10)
	f.Close()
	os.MkdirAll(r.path("u/r"), 0o755)
	os.Rename(filepath.Join(r.dir, "x"), r.path("u/r/f"))
	os.Mkdir(r.path(own), 0o700)
	if err := r.take(context.Background(), func(string, ...any) {}); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(r.path("u/r/f")); !bytes.Equal(b, thin) {
		t.Error("a file was replaced")
	}
}

// inNamespace runs F as root of a user namespace of its own, by this test's own binary, where that is allowed: it may mount
func inNamespace(t *testing.T, f func(dir string)) {
	if os.Getenv("IN_NAMESPACE") != "" {
		f(t.TempDir())
		return
	}
	c := exec.Command(os.Args[0], "-test.run=^"+t.Name()+"$", "-test.v")
	c.Env = append(os.Environ(), "IN_NAMESPACE=1")
	c.SysProcAttr = &syscall.SysProcAttr{Cloneflags: syscall.CLONE_NEWUSER | syscall.CLONE_NEWNS,
		UidMappings: []syscall.SysProcIDMap{{ContainerID: 0, HostID: os.Getuid(), Size: 1}},
		GidMappings: []syscall.SysProcIDMap{{ContainerID: 0, HostID: os.Getgid(), Size: 1}}}
	out, err := c.CombinedOutput()
	if strings.Contains(string(out), "NOT MOUNTED") || err != nil && len(out) == 0 {
		t.Skip("no user namespace here:", err)
	}
	if err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
}

// a file system that makes no holes: ramfs
func TestNoHoles(t *testing.T) {
	inNamespace(t, func(dir string) {
		if err := syscall.Mount("none", dir, "ramfs", 0, ""); err != nil {
			t.Skip("NOT MOUNTED:", err)
		}
		defer syscall.Unmount(dir, syscall.MNT_DETACH)
		r := setup(t, dir)
		r.round("")
		b := random(100 << 10)
		r.file("u/r/f", b, time.Hour)
		r.round("")
		r.round("")
		s, _ := r.load()
		if r.kind("u/r/f") != whole || !strings.Contains(s.Last.NoHoles, "no holes") || s.Last.Problem != "" || !bytes.Equal(r.fake.objects["u/r/f"], b) {
			t.Errorf("not copied and left whole: %+v", s.Last)
		}
		r.gets("/files/u/r/f", b)
	})
}

// the quota's board lies in the uploads' directory of a cluster: numbers of people's bytes, nobody's upload
func TestBoard(t *testing.T) {
	r := setup(t, t.TempDir())
	ctx, say := context.Background(), func(string, ...any) {}
	numbers := make([]byte, 100<<10)
	copy(numbers[page:], magic)      // even one that looks hollow
	key := ".board/used/chat/616e6e" // as deep as an upload of a second domain
	r.file(key, numbers, 48*time.Hour)
	r.file(".board/limit/616e6e", []byte("5"), 48*time.Hour)
	os.Mkdir(r.path(".board/closed"), 0)
	defer os.Chmod(r.path(".board/closed"), 0o755)
	r.file("u/r/f", random(100<<10), 48*time.Hour)
	r.round("")
	r.file(".board/used/cloud/616e6e", numbers, 48*time.Hour)
	if err := r.toS3(ctx, 1<<30, say); err != nil {
		t.Fatal(err)
	}
	r.fake.objects[key] = random(10)
	r.fake.objects[".board/used/chat/gone"] = random(10)
	r.round("")
	r.later(25 * time.Hour)
	r.round("")
	if err := r.take(ctx, say); err != nil {
		t.Fatal(err)
	}
	s, _ := r.load()
	if s.Last.Strange != 0 || s.Last.Whole+s.Last.Hollow != 1 || s.Last.Missing != 0 || len(r.fake.deleted) != 0 || len(r.fake.objects) != 4 {
		t.Errorf("the board was taken for uploads: %+v, deleted %v, %d objects", s.Last, r.fake.deleted, len(r.fake.objects))
	}
	if b, _ := os.ReadFile(r.path(key)); !bytes.Equal(b, numbers) {
		t.Error("a number was changed")
	}
	if _, err := os.Stat(r.path(".board/used/chat/gone")); err == nil {
		t.Error("take made a number")
	}
	asked := len(r.asked)
	for _, p := range []string{".board/used/chat/616e6e", "%2eboard/used/chat/616e6e", ".board/limit/616e6e", "%2Eboard/closed/x"} {
		for _, m := range []string{"GET", "HEAD", "PUT"} {
			if code, _, _ := r.ask(m, "/files/"+p, []byte("9")); code != 404 {
				t.Error(m, p, code)
			}
		}
	}
	if len(r.asked) != asked {
		t.Error("the server was asked for it")
	}
}

func TestAddresses(t *testing.T) {
	for _, c := range [][3]string{
		{"ejabberd", "u/r/a%20b", "u/r/a b"}, {"ejabberd", "two.test/u/r/n", "two.test/u/r/n"}, {"ejabberd", "u/r/a+b%25", "u/r/a+b%"},
		{"prosody", "01a2-df/a%20b.png", "01a2%2ddf.bin"}, {"openfire", "77g_0qf/x", "77g_0qf"}} {
		if k, ok := (&config{server: c[0]}).keyOf(c[1]); !ok || k != c[2] {
			t.Error(c, k, ok)
		}
	}
	if (&config{server: "prosody"}).isKey("x.bin~") {
		t.Error("Prosody's unfinished file")
	}
}

func TestMounts(t *testing.T) {
	m := "1 0 0:1 / / rw - overlay o rw\n2 1 0:2 / /uploads rw - nfs4 h:/x rw,vers=4.2,local_lock=none\n"
	for _, c := range [][2]string{{m, ""}, {strings.Replace(m, "local_lock=none", "local_lock=all", 1), "locks"}, {strings.Replace(m, "nfs4 h", "nfs h", 1), "locks"}, {"", ""}} {
		if why := badLocks(c[0], "/uploads/d"); (why == "") != (c[1] == "") {
			t.Error(c[0], why)
		}
	}
}
