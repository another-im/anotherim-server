// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

// s3uploads stands before an XMPP server's upload address (XEP-0363) and
// keeps the files' content in an S3 store. docs/uploads.md, "In an S3 store".
//
//	s3uploads            the service; its settings are the environment's
//	s3uploads status     what is where; not 0 when something is wrong
//	s3uploads to-s3 [N]  move the files from before the store was turned on, N MiB a second at most (20)
//	s3uploads take       make the files a bucket holds known here
//	s3uploads confirm    what is missing here may go from the store
//	s3uploads anew [N]   the store is lost for good: give up the N files whose content was there alone, and begin with an empty bucket
//	s3uploads pass [N]   the N files that look hollow by a mark not ours were uploaded so by somebody: pass them over
//	s3uploads look       the files in the directory, without a service or a store: "<whole> <bytes> <hollow> <1: it was ours before>"
//	s3uploads off        without them too: ends it, when nothing is hollow
package main

import (
	"cmp"
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

const socket = "/tmp/s3uploads.sock" // the commands' way to the service

type config struct {
	server, dir              string
	public, backend          *url.URL
	most                     int64
	settle, keep, gone, each time.Duration
}

func fail(f string, a ...any) { fmt.Fprintf(os.Stderr, "s3uploads: "+f+"\n", a...); os.Exit(1) }

func need(name string) string {
	v := os.Getenv(name)
	if v == "" {
		fail("%s is not set", name)
	}
	return v
}

func address(name, value string) *url.URL {
	u, err := url.Parse(value)
	if err != nil || u.Host == "" || u.Scheme != "http" && u.Scheme != "https" || u.User != nil || u.RawQuery != "" {
		fail("%s is an http or https address", name)
	}
	return u
}

func length(name string, d time.Duration) time.Duration {
	if v := os.Getenv(name); v != "" {
		var err error
		if d, err = time.ParseDuration(v); err != nil || d <= 0 {
			fail("%s is a time such as 1h", name)
		}
	}
	return d
}

func settings() *config {
	c := &config{server: need("UPLOADS_SERVER"), dir: filepath.Clean(need("UPLOADS_DIR")), most: 100 << 20,
		settle: 15 * time.Minute,
		keep:   length("UPLOADS_KEEP", time.Hour),    // a copied file stays whole on the disk so long
		gone:   length("UPLOADS_GONE", 24*time.Hour), // a deleted one stays in the store so long
		each:   length("UPLOADS_ROUND", 10*time.Minute)}
	if c.server != "ejabberd" && c.server != "prosody" && c.server != "openfire" {
		fail("UPLOADS_SERVER is ejabberd, prosody or openfire")
	}
	return c
}

func openStore() *store {
	s := &store{base: address("S3_ENDPOINT", need("S3_ENDPOINT")), bucket: need("S3_BUCKET"), region: os.Getenv("S3_REGION"), key: need("S3_KEY"), secret: need("S3_SECRET")}
	if s.region == "" {
		s.region = "us-east-1"
	}
	pool, _ := x509.SystemCertPool()
	if pool == nil {
		pool = x509.NewCertPool()
	}
	if f := os.Getenv("S3_CA"); f != "" {
		b, err := os.ReadFile(f)
		if err != nil || !pool.AppendCertsFromPEM(b) {
			fail("S3_CA: %s has no certificate", f)
		}
	}
	s.http = &http.Client{
		Transport: &http.Transport{ // no proxy of the environment's, and no redirects: the key is for this address
			DialContext:         (&net.Dialer{Timeout: 5 * time.Second}).DialContext,
			TLSClientConfig:     &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12},
			TLSHandshakeTimeout: 10 * time.Second, ResponseHeaderTimeout: time.Minute,
			MaxIdleConnsPerHost: 50, IdleConnTimeout: 30 * time.Second, DisableCompression: true},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	return s
}

func main() {
	switch {
	case len(os.Args) == 1:
		serve()
	case os.Args[1] == "look":
		look(settings())
	case os.Args[1] == "off":
		w := &work{config: settings()}
		err := errBusy
		if s, e := w.load(); s == nil {
			err = cmp.Or(e, w.off()) // (nothing is made in a directory that may be the wrong one)
		}
		for n := 0; n < 30 && err == errBusy; n++ {
			if err = w.alone(w.off); err == errBusy {
				time.Sleep(time.Second)
			}
		}
		if err != nil {
			fail("%v", bare(err))
		}
	default:
		ask(strings.Join(os.Args[1:], "/"))
	}
}

func look(c *config) {
	w := &work{config: c}
	s, err := w.load()
	if err != nil {
		fail("%v", bare(err))
	}
	n, ours := counts{}, 0
	if s != nil || w.hasEnded() {
		ours = 1
	}
	err = w.walk(func(key string, i fs.FileInfo) error {
		k, err := w.kindAt(key, w.getID(), i.Size())
		n.add(k, false, i.Size())
		return err
	})
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		fail("%v", err)
	}
	fmt.Println(n.Whole, n.WholeBytes, n.Hollow+n.Strange, ours)
}

func ask(command string) {
	c := &http.Client{Transport: &http.Transport{DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", socket)
	}}}
	a, err := c.Post("http://s3uploads/"+command, "", nil)
	if err != nil {
		fail("the service does not run here")
	}
	_, err = io.Copy(os.Stdout, a.Body)
	if a.StatusCode == http.StatusNotFound {
		os.Exit(2)
	}
	if err != nil || a.Trailer.Get("Result") != "ok" {
		os.Exit(1)
	}
}

func (w *work) commands(a http.ResponseWriter, r *http.Request) {
	args := strings.Split(strings.Trim(r.URL.Path, "/"), "/")
	a.Header().Set("Trailer", "Result")
	say := func(f string, v ...any) {
		fmt.Fprintf(a, f+"\n", v...)
		_ = http.NewResponseController(a).Flush()
	}
	var f func() error
	switch {
	case args[0] == "status" && len(args) == 1:
		if err := w.status(say); err != nil {
			say("WRONG: %v", err)
			return
		}
		a.Header().Set("Result", "ok")
		return
	case args[0] == "to-s3" && len(args) <= 2:
		rate := int64(20)
		if len(args) == 2 {
			if n, err := strconv.ParseInt(args[1], 10, 32); err == nil && n > 0 {
				rate = n
			} else {
				say("the speed is a number of MiB a second")
				return
			}
		}
		f = func() error { return w.toS3(r.Context(), rate<<20, say) }
	case args[0] == "anew" && len(args) <= 2:
		lost := -1
		if len(args) == 2 {
			if n, err := strconv.Atoi(args[1]); err == nil && n >= 0 {
				lost = n
			}
		}
		f = func() error { return w.anew(r.Context(), lost, say) }
	case args[0] == "pass" && len(args) <= 2:
		count := -1
		if len(args) == 2 {
			if n, err := strconv.Atoi(args[1]); err == nil && n >= 0 {
				count = n
			}
		}
		f = func() error { return w.pass(count, say) }
	case args[0] == "take" && len(args) == 1:
		f = func() error { return w.take(r.Context(), say) }
	case args[0] == "confirm" && len(args) == 1:
		f = func() error { return w.confirm(say) }
	default:
		http.Error(a, "status, to-s3 [MiB a second], take, confirm, anew [files lost] or pass [files]", http.StatusNotFound)
		return
	}
	err := errBusy
	for n := 0; n < 60 && err == errBusy && r.Context().Err() == nil; n++ {
		if err = w.alone(f); err == errBusy {
			time.Sleep(time.Second)
		}
	}
	if err == errBusy {
		err = errors.New("a round or another command is at work, on this node or another: try again")
	}
	if err != nil {
		say("NOT DONE: %v", err)
		return
	}
	a.Header().Set("Result", "ok")
}

func (w *work) status(say func(string, ...any)) error {
	s, err := w.load()
	if err != nil {
		return err
	}
	if s == nil || s.Last.At == 0 {
		return errors.New("there was no round yet")
	}
	c, ago := s.Last, time.Since(time.Unix(s.Last.At, 0)).Round(time.Second)
	say("%d files are in the store and hollow here (%s)", c.Hollow, human(c.HollowBytes))
	say("%d files are whole on the disk (%s)", c.Whole, human(c.WholeBytes))
	say("%d of them are from before the store was turned on (%s) and stay until they are moved", c.Local, human(c.LocalBytes))
	if c.Problem == "" {
		say("%d wait to be copied, %d in the store belong to deleted files", c.Waiting, c.Missing)
	}
	if c.Passed > 0 {
		say("%d were uploaded with a store's mark in them: passed over, and given out to nobody", c.Passed)
	}
	say("as of %s ago", ago)
	if c.NoHoles != "" {
		say("files stay whole on this file system: %s", c.NoHoles)
	}
	switch {
	case c.Problem != "":
		return errors.New(c.Problem)
	case c.Lost > 0:
		return fmt.Errorf("%d hollow files are not in the store: put a newer backup of the bucket back", c.Lost)
	case c.Strange > 0:
		return fmt.Errorf("%d files look hollow and are not by this store's mark, they are given out to nobody: `pass` says more", c.Strange)
	case ago > 24*time.Hour+3*w.each:
		return errors.New("no round for more than a day: does the directory answer?")
	}
	return nil
}

func serve() {
	c := settings()
	c.public, c.backend = address("UPLOAD_URL", strings.TrimSuffix(need("UPLOAD_URL"), "/")+"/"), address("UPLOADS_BACKEND", need("UPLOADS_BACKEND"))
	w := &work{config: c, st: openStore(), copies: make(chan string, 10000)}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()
	if err := os.MkdirAll(c.dir, 0o750); err != nil {
		fail("%v", err)
	}
	// before the first upload comes in: which files were here already
	for {
		err := w.alone(func() error { _, err := w.belong(ctx); return err })
		s, e := w.load()
		if e == nil && s != nil {
			break
		} else if ctx.Err() != nil {
			return
		}
		slog.Error("not ready, trying again", "error", errors.Join(err, e))
		time.Sleep(2 * time.Second)
	}
	var wg sync.WaitGroup
	for range 4 {
		wg.Go(func() { w.copier(ctx) })
	}
	wg.Go(func() {
		for t := time.NewTicker(c.each); ; {
			_ = w.round(ctx) // (it says itself what is wrong)
			select {
			case <-ctx.Done():
				return
			case <-t.C:
			}
		}
	})
	os.Remove(socket)
	l, err := net.Listen("unix", socket)
	if err != nil {
		fail("%v", err)
	}
	go func() { _ = http.Serve(l, http.HandlerFunc(w.commands)) }()
	listen := os.Getenv("UPLOADS_LISTEN")
	if listen == "" {
		listen = ":5445"
	}
	s := &http.Server{Addr: listen, Handler: newProxy(w), ReadHeaderTimeout: 10 * time.Second, IdleTimeout: time.Minute, MaxHeaderBytes: 16 << 10}
	go func() {
		<-ctx.Done()
		c, cancel := context.WithTimeout(context.Background(), 20*time.Second)
		defer cancel()
		_ = s.Shutdown(c)
	}()
	slog.Info("ready", "server", c.server, "listen", listen, "bucket", w.st.bucket)
	if err := s.ListenAndServe(); !errors.Is(err, http.ErrServerClosed) {
		fail("%v", err)
	}
	wg.Wait()
}
