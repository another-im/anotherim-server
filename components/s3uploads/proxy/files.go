// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

package main

// The files as the server keeps them: where an address's file lies, which
// are hollow, and how one is made so.
//
// A hollow file has its name, size and time, its first 4 KiB (Openfire tells
// the type by them), a mark in the next, and then a hole. The mark is an HMAC
// of the file's path and size under the id that lies beside the files and in
// the bucket, so nobody who uploads can write one, and a file copied or
// restored by whatever tool, its hole filled with zeros, is known all the same.

import (
	"bufio"
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

const (
	own     = ".s3uploads"   // our directory among the server's files, and the prefix of our id in the bucket
	ended   = own + "-ended" // it was ours, and nothing was hollow when it ended: the other nodes of a cluster end it too
	board   = ".board"       // the common quota's numbers in a cluster (UPLOAD_DIR/.board): not ours, and no upload
	page    = 4096
	least   = 64 << 10 // smaller files stay whole on the disk (they are copied too)
	magic   = "\x00hollow, in S3\x00\x01"
	markLen = len(magic) + sha256.Size
)

var errBusy = errors.New("in use")

// name is a file in our log: not its address, which is all one needs to read it
func name(key string) string {
	h := sha256.Sum256([]byte(key))
	return "file " + hex.EncodeToString(h[:4])
}

// keyOf is the file of an address, its escaped path below UPLOAD_URL's, as a path below the server's directory
func (c *config) keyOf(escaped string) (string, bool) {
	parts := strings.Split(escaped, "/")
	for i, p := range parts {
		d, err := url.PathUnescape(p)
		if err != nil || d == "" || d == "." || d == ".." || d == own || strings.ContainsAny(d, "/\x00") {
			return "", false
		}
		parts[i] = d
	}
	switch {
	case c.server == "ejabberd" && len(parts) >= 3: // [<domain>/]<account>/<random>/<name>
	case c.server == "prosody" && len(parts) == 2: // <slot>/<name>: Prosody's own encoding of file names
		var b strings.Builder
		for _, x := range []byte(parts[0]) {
			if x >= 'a' && x <= 'z' || x >= 'A' && x <= 'Z' || x >= '0' && x <= '9' {
				b.WriteByte(x)
			} else {
				fmt.Fprintf(&b, "%%%02x", x)
			}
		}
		parts = []string{b.String() + ".bin"}
	case c.server == "openfire" && len(parts) == 2: // <id>/<name>
		parts = parts[:1]
	default:
		return "", false
	}
	key := strings.Join(parts, "/")
	return key, c.isKey(key)
}

// isKey: whether KEY is a finished upload's path as the server lays them out; nothing else in the directory or the bucket is touched
func (c *config) isKey(key string) bool {
	if !fs.ValidPath(key) || strings.HasPrefix(key, own) || key == board || strings.HasPrefix(key, board+"/") || strings.ContainsRune(key, 0) {
		return false
	}
	switch n := strings.Count(key, "/"); c.server {
	case "ejabberd":
		return n == 2 || n == 3
	case "prosody":
		return n == 0 && strings.HasSuffix(key, ".bin")
	default:
		return n == 0
	}
}

func (c *config) path(key string) string { return filepath.Join(c.dir, filepath.FromSlash(key)) }

func mark(id, key string, size int64) []byte {
	return append([]byte(magic), mac([]byte(id), fmt.Sprintf("%d %s", size, key))...)
}

type kind int

const (
	whole kind = iota
	hollow
	doubtful // a mark that is not ours, or whose id is not known, with zeros behind it: never content
	passed   // such a one, and the operator said that no store ever had it (`pass`): still never given out, and in nobody's way
)

func kindOf(f io.ReaderAt, id, key string, size int64) (kind, error) {
	if size < least {
		return whole, nil
	}
	b := make([]byte, markLen)
	if _, err := f.ReadAt(b, page); err != nil {
		return doubtful, err
	}
	switch {
	case !bytes.HasPrefix(b, []byte(magic)):
		return whole, nil
	case id != "" && hmac.Equal(b, mark(id, key, size)):
		return hollow, nil
	}
	if zeros, err := blank(f, 2*page, least); err != nil || zeros {
		return doubtful, err
	}
	return whole, nil // what somebody uploaded
}

// blank: whether there is nothing but zeros in F between FROM and TO
func blank(f io.ReaderAt, from, to int64) (bool, error) {
	b, nothing := make([]byte, 1<<16), make([]byte, 1<<16)
	for from < to {
		n := min(to-from, int64(len(b)))
		if _, err := f.ReadAt(b[:n], from); err != nil {
			return false, err
		}
		if !bytes.Equal(b[:n], nothing[:n]) {
			return false, nil
		}
		from += n
	}
	return true, nil
}

// bare is an error without the file's path, which is its address
func bare(err error) error {
	var p *fs.PathError
	var l *os.LinkError
	switch {
	case errors.As(err, &p):
		return fmt.Errorf("%s: %w", p.Op, p.Err)
	case errors.As(err, &l):
		return fmt.Errorf("%s: %w", l.Op, l.Err)
	}
	return err
}

// lock takes a lock of the open file (not of the process), or says errBusy; it never waits. The kernel lets go when the file is closed or the program dies.
func lock(f *os.File, kind int16) error {
	const setlk = 37 // F_OFD_SETLK
	err := syscall.FcntlFlock(f.Fd(), setlk, &syscall.Flock_t{Type: kind})
	if errors.Is(err, syscall.EAGAIN) || errors.Is(err, syscall.EACCES) {
		return errBusy
	}
	return err
}

// makeHollow writes the mark, on the disk before anything goes, then the hole
func makeHollow(f *os.File, id, key string, size int64, mod time.Time) error {
	if _, err := f.WriteAt(mark(id, key, size), page); err != nil {
		return err
	}
	if err := f.Sync(); err != nil {
		return err
	}
	if err := punch(f, 2*page, size-2*page); err != nil {
		return err
	}
	return times(f, mod)
}

func times(f *os.File, mod time.Time) error {
	return os.Chtimes(fmt.Sprintf("/proc/self/fd/%d", f.Fd()), mod, mod)
}

func punch(f *os.File, from, n int64) error {
	return syscall.Fallocate(int(f.Fd()), 3, from, n) // KEEP_SIZE | PUNCH_HOLE
}

func blocks(i fs.FileInfo) int64 { return i.Sys().(*syscall.Stat_t).Blocks * 512 }

// canHollow: "" when this file system makes holes and its locks hold between the nodes, else why not
func (c *config) canHollow() string {
	mounts, _ := os.ReadFile("/proc/self/mountinfo")
	if why := badLocks(string(mounts), c.dir); why != "" {
		return why
	}
	// a full disk tells nothing, and is when hollowing is needed most: it goes on (where no hole can be made the file is marked, whole, and given out from the store)
	full := func(err error) bool { return errors.Is(err, syscall.ENOSPC) || errors.Is(err, syscall.EDQUOT) }
	f, err := os.CreateTemp(c.path(own), "probe")
	if full(err) {
		return ""
	} else if err != nil {
		return bare(err).Error()
	}
	defer os.Remove(f.Name())
	defer f.Close()
	before := int64(0)
	if _, err = f.Write(bytes.Repeat([]byte{1}, 1<<20)); err == nil {
		if err = f.Sync(); err == nil {
			i, _ := f.Stat()
			before = blocks(i)
			err = punch(f, 2*page, 1<<20-2*page)
		}
	}
	if full(err) {
		return ""
	} else if err != nil {
		return "it makes no holes in files (" + bare(err).Error() + ")"
	}
	f.Sync()
	if i, err := f.Stat(); err != nil || blocks(i) > before/2 {
		return "it makes no holes in files"
	}
	if err := lock(f, syscall.F_WRLCK); err != nil {
		return "it has no locks (" + err.Error() + ")"
	}
	return ""
}

// badLocks looks DIR's mount up in /proc/self/mountinfo: NFS before 4, or with local locks, says yes to every lock and keeps no other node out
func badLocks(mounts, dir string) (why string) {
	best := -1
	for s := bufio.NewScanner(strings.NewReader(mounts)); s.Scan(); {
		a, b, ok := strings.Cut(s.Text(), " - ")
		l, r := strings.Fields(a), strings.Fields(b)
		if !ok || len(l) < 5 || len(r) < 3 {
			continue
		}
		at := strings.TrimSuffix(l[4], "/")
		if (dir != at && !strings.HasPrefix(dir, at+"/")) || len(at) < best {
			continue
		}
		best, why = len(at), ""
		if r[0] == "nfs" || strings.HasPrefix(r[0], "nfs") && (strings.Contains(r[2], "local_lock=") && !strings.Contains(r[2], "local_lock=none")) {
			why = "its locks do not reach the other nodes (NFS 4 without nolock is needed)"
		}
	}
	return why
}
