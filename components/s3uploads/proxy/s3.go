// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

package main

// The few requests to an S3 store this program makes, signed with AWS
// Signature Version 4, path-style. Nothing here is more than RustFS and
// Garage both have: no conditional writes, no checksums in answers.

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

var errGone = errors.New("the store has no such object")

type store struct {
	base                        *url.URL
	bucket, region, key, secret string
	http                        *http.Client
}

type object struct {
	size int64
	mod  time.Time
}

// escape is SigV4's encoding: everything but letters, digits and -_.~ (and /, in a path)
func escape(s string, slash bool) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.IndexByte("-_.~", c) >= 0 || slash && c == '/' {
			b.WriteByte(c)
		} else {
			fmt.Fprintf(&b, "%%%02X", c)
		}
	}
	return b.String()
}

func mac(key []byte, data string) []byte {
	h := hmac.New(sha256.New, key)
	h.Write([]byte(data))
	return h.Sum(nil)
}

const emptySum = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

func (s *store) sign(r *http.Request, query, sum string, now time.Time) {
	day, stamp := now.UTC().Format("20060102"), now.UTC().Format("20060102T150405Z")
	r.Header.Set("X-Amz-Date", stamp)
	r.Header.Set("X-Amz-Content-Sha256", sum)
	names, head := "host;x-amz-content-sha256;x-amz-date", "host:"+r.URL.Host+"\nx-amz-content-sha256:"+sum+"\nx-amz-date:"+stamp+"\n"
	if m := r.Header.Get("X-Amz-Meta-Mtime"); m != "" {
		names, head = names+";x-amz-meta-mtime", head+"x-amz-meta-mtime:"+m+"\n"
	}
	h := sha256.Sum256([]byte(r.Method + "\n" + r.URL.EscapedPath() + "\n" + query + "\n" + head + "\n" + names + "\n" + sum))
	scope := day + "/" + s.region + "/s3/aws4_request"
	k := mac(mac(mac(mac([]byte("AWS4"+s.secret), day), s.region), "s3"), "aws4_request")
	r.Header.Set("Authorization", "AWS4-HMAC-SHA256 Credential="+s.key+"/"+scope+", SignedHeaders="+names+
		", Signature="+hex.EncodeToString(mac(k, "AWS4-HMAC-SHA256\n"+stamp+"\n"+scope+"\n"+hex.EncodeToString(h[:]))))
}

// do sends a request about KEY (the bucket itself when empty); an answer of 300 or more is an error, 404 for an object errGone
func (s *store) do(ctx context.Context, method, key, query string, head map[string]string, body io.Reader, size int64, sum string) (*http.Response, error) {
	u := *s.base
	u.Path, u.RawPath, u.RawQuery = "/"+s.bucket, "/"+escape(s.bucket, false), query
	if key != "" {
		u.Path, u.RawPath = u.Path+"/"+key, u.RawPath+"/"+escape(key, true)
	}
	r, err := http.NewRequestWithContext(ctx, method, u.String(), body)
	if err != nil {
		return nil, err
	}
	r.ContentLength = size
	for k, v := range head {
		r.Header.Set(k, v)
	}
	s.sign(r, query, sum, time.Now())
	a, err := s.http.Do(r)
	if err != nil {
		var u *url.Error
		if errors.As(err, &u) {
			err = u.Err // without the address, which has a file's name in it
		}
		return nil, fmt.Errorf("the store does not answer: %w", err)
	}
	if a.StatusCode < 300 {
		return a, nil
	}
	defer a.Body.Close()
	var e struct{ Code string }
	_ = xml.NewDecoder(io.LimitReader(a.Body, 1<<16)).Decode(&e)
	if a.StatusCode == 404 && key != "" && e.Code != "NoSuchBucket" {
		return nil, errGone
	}
	return nil, fmt.Errorf("the store says %d %s", a.StatusCode, e.Code)
}

// bound gives a request the time SIZE bytes take at 64 KiB a second, and two minutes
func bound(ctx context.Context, size int64) (context.Context, context.CancelFunc) {
	return context.WithTimeout(ctx, 2*time.Minute+time.Duration(size>>16)*time.Second)
}

// put stores SIZE bytes of BODY, whose SHA-256 is SUM: the store refuses others
func (s *store) put(ctx context.Context, key string, body io.Reader, size int64, sum string, mod time.Time) error {
	ctx, cancel := bound(ctx, size)
	defer cancel()
	if size == 0 {
		body = nil
	}
	a, err := s.do(ctx, "PUT", key, "", map[string]string{"Content-Type": "application/octet-stream", "X-Amz-Meta-Mtime": strconv.FormatInt(mod.Unix(), 10)}, body, size, sum)
	if err == nil {
		a.Body.Close()
	}
	return err
}

// get opens KEY from FROM on, at most N bytes of it (0: all)
func (s *store) get(ctx context.Context, key string, from, n int64) (*http.Response, error) {
	h := map[string]string{"Accept-Encoding": "identity"}
	if n > 0 {
		h["Range"] = fmt.Sprintf("bytes=%d-%d", from, from+n-1)
	} else if from > 0 {
		h["Range"] = fmt.Sprintf("bytes=%d-", from)
	}
	a, err := s.do(ctx, "GET", key, "", h, nil, 0, emptySum)
	if err == nil && from > 0 && a.StatusCode != 206 {
		a.Body.Close()
		return nil, errors.New("the store does not give a part of an object")
	}
	return a, err
}

func (s *store) size(ctx context.Context, key string) (int64, error) {
	a, err := s.do(ctx, "HEAD", key, "", map[string]string{"Accept-Encoding": "identity"}, nil, 0, emptySum)
	if err != nil {
		return 0, err
	}
	a.Body.Close()
	return a.ContentLength, nil
}

func (s *store) remove(ctx context.Context, key string) error {
	a, err := s.do(ctx, "DELETE", key, "", nil, nil, 0, emptySum)
	if err == nil {
		a.Body.Close()
	}
	return err
}

// list calls F for every object, a page of a thousand at a time
func (s *store) list(ctx context.Context, f func(key string, o object)) error {
	token := ""
	for {
		q := "list-type=2"
		if token != "" {
			q = "continuation-token=" + escape(token, false) + "&" + q
		}
		c, cancel := bound(ctx, 0)
		a, err := s.do(c, "GET", "", q, nil, nil, 0, emptySum)
		var page struct {
			IsTruncated           bool
			NextContinuationToken string
			Contents              []struct {
				Key          string
				Size         int64
				LastModified time.Time
			}
		}
		if err == nil {
			err = xml.NewDecoder(a.Body).Decode(&page)
			a.Body.Close()
		}
		cancel()
		if err != nil {
			return err
		}
		for _, o := range page.Contents {
			f(o.Key, object{o.Size, o.LastModified})
		}
		if !page.IsTruncated {
			return nil
		}
		if page.NextContinuationToken == "" || page.NextContinuationToken == token {
			return errors.New("the store's list has no next page and is not at its end")
		}
		token = page.NextContinuationToken
	}
}

// where names the bucket in full, for the operator
func (s *store) where() string { return "the bucket " + s.bucket + " at " + s.base.String() }

func (s *store) bucketThere(ctx context.Context) (bool, error) {
	c, cancel := bound(ctx, 0)
	defer cancel()
	a, err := s.do(c, "GET", "", "list-type=2&max-keys=1", nil, nil, 0, emptySum)
	if err == nil {
		a.Body.Close()
		return true, nil
	}
	if strings.Contains(err.Error(), " 404 ") {
		return false, nil
	}
	return false, err
}

// bucketReady makes the bucket when there is none and the key may
func (s *store) bucketReady(ctx context.Context) error {
	if there, err := s.bucketThere(ctx); there || err != nil {
		return err
	}
	c, cancel := bound(ctx, 0)
	defer cancel()
	a, err := s.do(c, "PUT", "", "", nil, nil, 0, emptySum)
	if err != nil {
		return fmt.Errorf("there is no bucket %s, and it cannot be made (%w): make it with your store's own tool", s.bucket, err)
	}
	a.Body.Close()
	return nil
}
