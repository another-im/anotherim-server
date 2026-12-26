// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

package main

// The requests. The server decides everything it decided before: a PUT goes
// through to it as it is, and for a GET it is asked by HEAD whether there is
// such a file and under which headers. Only the bytes come from here: from the
// store when the file is hollow, else from the disk.

import (
	"context"
	"errors"
	"io"
	"io/fs"
	"log/slog"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"strings"
	"syscall"
	"time"
)

const stall = 15 * time.Minute // without a byte, until a client is given up: more than any of the servers allows

type proxy struct {
	*work
	back  *httputil.ReverseProxy
	asker *http.Client
}

func newProxy(w *work) *proxy {
	t := &http.Transport{MaxIdleConnsPerHost: 50, IdleConnTimeout: 30 * time.Second, ResponseHeaderTimeout: 5 * time.Minute, DisableCompression: true}
	p := &proxy{work: w, asker: &http.Client{Transport: t, Timeout: time.Minute, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}}
	p.back = &httputil.ReverseProxy{
		Transport: t,
		Rewrite: func(r *httputil.ProxyRequest) { // (what the client says of forwarding is gone by now)
			r.Out.URL.Scheme, r.Out.URL.Host, r.Out.Host = w.backend.Scheme, w.backend.Host, w.public.Host
		},
		ModifyResponse: func(a *http.Response) error {
			if key, ok := a.Request.Context().Value(keyOf{}).(string); ok && a.StatusCode == http.StatusCreated {
				w.came(key)
			}
			return nil
		},
		ErrorHandler: func(a http.ResponseWriter, _ *http.Request, err error) {
			slog.Warn("the server did not take a request", "error", reason(err))
			away(a)
		},
	}
	return p
}

type keyOf struct{}

// reason is an error without the address, which has the file's in it
func reason(err error) error {
	var u *url.Error
	if errors.As(err, &u) {
		return u.Err
	}
	return err
}

func away(a http.ResponseWriter) {
	a.Header().Set("Retry-After", "60")
	a.Header().Set("Access-Control-Allow-Origin", "*")
	http.Error(a, "the files are away, try again later", http.StatusServiceUnavailable)
}

// patient lets each read of a body, and each write of what it gave, take as long as `stall`, however long the whole takes
type patient struct {
	io.Reader
	io.Closer
	move func(time.Time) error
}

func (p patient) Read(b []byte) (int, error) {
	_ = p.move(time.Now().Add(stall))
	return p.Reader.Read(b)
}

func (p *proxy) ServeHTTP(a http.ResponseWriter, r *http.Request) {
	rest, ok := strings.CutPrefix(r.URL.EscapedPath(), p.public.EscapedPath())
	key := ""
	if ok {
		key, ok = p.keyOf(rest)
	}
	if !ok {
		http.NotFound(a, r)
		return
	}
	switch r.Method {
	case http.MethodPut:
		if r.ContentLength < 0 {
			http.Error(a, "the length is needed", http.StatusLengthRequired)
			return
		}
		if r.ContentLength > p.most {
			http.Error(a, "too large", http.StatusRequestEntityTooLarge)
			return
		}
		if r.ContentLength > 0 {
			r.Body = patient{r.Body, r.Body, http.NewResponseController(a).SetReadDeadline}
		}
		p.back.ServeHTTP(a, r.WithContext(context.WithValue(r.Context(), keyOf{}, key)))
	case http.MethodOptions:
		r.Body, r.ContentLength = http.NoBody, 0
		p.back.ServeHTTP(a, r)
	case http.MethodGet, http.MethodHead:
		p.get(a, r, key)
	default:
		a.Header().Set("Allow", "GET, HEAD, PUT, OPTIONS")
		http.Error(a, "no such method here", http.StatusMethodNotAllowed)
	}
}

func (p *proxy) get(a http.ResponseWriter, r *http.Request, key string) {
	u := *p.backend
	u.Path, u.RawPath = r.URL.Path, r.URL.RawPath
	q, err := http.NewRequestWithContext(r.Context(), http.MethodHead, u.String(), nil)
	if err != nil {
		http.NotFound(a, r)
		return
	}
	q.Host = p.public.Host
	s, err := p.asker.Do(q)
	if err != nil {
		slog.Warn("the server does not answer", "error", reason(err))
		away(a)
		return
	}
	s.Body.Close()
	h := a.Header()
	for k, v := range s.Header {
		switch k {
		case "Connection", "Keep-Alive", "Transfer-Encoding", "Content-Length", "Accept-Ranges", "Date", "Server":
		default:
			h[k] = v
		}
	}
	if s.StatusCode != http.StatusOK {
		a.WriteHeader(s.StatusCode)
		return
	}
	f, err := os.Open(p.path(key))
	if errors.Is(err, fs.ErrNotExist) { // deleted in this moment
		http.NotFound(a, r)
		return
	} else if err != nil {
		slog.Error("a file cannot be opened", "file", name(key), "error", errors.Unwrap(err))
		away(a)
		return
	}
	defer f.Close()
	i, err := f.Stat()
	if err != nil {
		away(a)
		return
	}
	// a file that is being read whole is not made hollow; one that is being made so is in the store already
	k, held := hollow, lock(f, syscall.F_RDLCK)
	if held != errBusy {
		if k, err = kindOf(f, p.getID(), key, i.Size()); k == doubtful && err == nil {
			_, _ = p.load() // another node may have found the id meanwhile, or a new one
			k, err = kindOf(f, p.getID(), key, i.Size())
		}
	}
	move := http.NewResponseController(a).SetWriteDeadline
	var body io.ReadSeeker = f
	if err != nil || k == doubtful {
		slog.Error("a file is hollow, and not by the mark of this directory's store: it is not given out", "file", name(key))
		away(a)
		return
	}
	if k == hollow {
		o := &remote{ctx: r.Context(), st: p.st, key: key, size: i.Size()}
		defer o.Close()
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		n, err := p.st.size(ctx, key)
		cancel()
		if err != nil || n != i.Size() {
			slog.Error("a hollow file cannot be had from the store", "file", name(key), "error", err)
			for x := range h {
				delete(h, x)
			}
			away(a)
			return
		}
		body = o
	}
	if e := h.Get("Etag"); e != "" && !strings.HasSuffix(e, `"`) { // ejabberd and Openfire leave out the quotes, and then no client's question matches
		h.Set("Etag", `"`+e+`"`)
	}
	if h.Get("Content-Type") == "" { // Openfire, when it cannot tell: nothing is guessed from what somebody uploaded
		h.Set("Content-Type", "application/octet-stream")
	}
	h.Set("X-Content-Type-Options", "nosniff")
	mod, _ := http.ParseTime(h.Get("Last-Modified"))
	if strings.Contains(r.Header.Get("Range"), ",") {
		r.Header.Del("Range") // many small parts would be as many requests to the store
	}
	http.ServeContent(a, r, "", mod, struct {
		io.Reader
		io.Seeker
	}{patient{body, nil, move}, body})
}

// remote reads an object from where it was last told to
type remote struct {
	ctx      context.Context
	st       *store
	key      string
	at, size int64
	body     io.ReadCloser
	stop     context.CancelFunc
}

func (o *remote) Seek(n int64, from int) (int64, error) {
	switch from {
	case io.SeekCurrent:
		n += o.at
	case io.SeekEnd:
		n += o.size
	}
	if n < 0 {
		return 0, errors.New("before the start")
	}
	if n != o.at {
		o.Close()
	}
	o.at = n
	return n, nil
}

func (o *remote) Read(b []byte) (int, error) {
	if o.at >= o.size {
		return 0, io.EOF
	}
	if o.body == nil {
		ctx, stop := context.WithCancel(o.ctx)
		a, err := o.st.get(ctx, o.key, o.at, 0)
		if err != nil {
			stop()
			slog.Error("the store broke off", "file", name(o.key), "error", err)
			return 0, err
		}
		o.body, o.stop = a.Body, stop
	}
	silent := time.AfterFunc(time.Minute, o.stop)
	n, err := o.body.Read(b)
	silent.Stop()
	o.at += int64(n)
	return n, err
}

func (o *remote) Close() {
	if o.body != nil {
		o.stop()
		o.body.Close()
		o.body = nil
	}
}
