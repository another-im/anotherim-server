// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

package main

// What goes on beside the requests: copies to the store, hollowing, and what
// the server has deleted taken out of the store. In a cluster a program like
// this runs beside every node over one directory; a lock lets one at a time
// do this work, and every step may be broken off and begun again.

import (
	"bytes"
	"cmp"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"os"
	"path"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"
)

// state is what lasts, beside the files (.s3uploads/state)
type state struct {
	ID        string           // the same in the bucket; empty until this directory and the bucket belong together
	New       string           // an id on its way there
	Old       []string         // of stores given up by `anew`: should one turn up after all, `take` knows it
	Missing   map[string]int64 // in the bucket and not here: since when
	Confirmed map[string]bool  // of these, those the operator said may go
	Passed    map[string]bool  // files that look hollow and that no store ever had, by the operator's word: somebody uploaded them so
	Was       string           // the id before UPLOAD_STORE=local: the bucket is ours still
	Last      counts
}

type counts struct {
	At                              int64
	Whole, WholeBytes               int64 // on the disk
	Hollow, HollowBytes             int64
	Local, LocalBytes               int64 // whole, from before UPLOAD_STORE=s3: not moved without the command
	Waiting, Lost, Missing, Objects int64 // not copied yet; hollow and not in the store; in the store and not here
	Strange, Passed                 int64 // hollow by a mark that is not ours; of these, those passed over
	Problem, NoHoles                string
}

type work struct {
	*config
	st     *store
	mu     sync.Mutex
	id     string // as last read
	passed map[string]bool
	copies chan string
}

func (w *work) setID(id string) { w.mu.Lock(); w.id = id; w.mu.Unlock() }
func (w *work) getID() string   { w.mu.Lock(); defer w.mu.Unlock(); return w.id }

// replace writes a file of ours whole or not at all
func (w *work) replace(name string, data []byte) error {
	tmp := w.path(own + "/" + name + ".new")
	f, err := os.OpenFile(tmp, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	_, err = f.Write(data)
	if e := f.Sync(); err == nil {
		err = e
	}
	if e := f.Close(); err == nil {
		err = e
	}
	if err != nil {
		return err
	}
	return os.Rename(tmp, w.path(own+"/"+name))
}

func (w *work) load() (*state, error) {
	b, err := os.ReadFile(w.path(own + "/state"))
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	s := &state{}
	if err == nil {
		err = json.Unmarshal(b, s)
	}
	if err != nil {
		return nil, err
	}
	w.mu.Lock()
	w.id, w.passed = s.ID, s.Passed
	w.mu.Unlock()
	return s, nil
}

func (w *work) save(s *state) error {
	b, err := json.Marshal(s)
	if err != nil {
		return err
	}
	return w.replace("state", b)
}

func (w *work) older() (map[string]bool, error) {
	b, err := os.ReadFile(w.path(own + "/older"))
	if err != nil {
		return nil, err
	}
	m := map[string]bool{}
	for _, k := range strings.Split(string(b), "\x00") {
		if k != "" {
			m[k] = true
		}
	}
	return m, nil
}

// isOld: from before UPLOAD_STORE=s3, by its own name or, where a directory could not be read then, by the directory's
func isOld(old map[string]bool, key string) bool {
	for d := key; !old[key]; key = d + "/" {
		if d = path.Dir(d); d == "." {
			return false
		}
	}
	return true
}

func (w *work) saveOlder(m map[string]bool) error {
	var b bytes.Buffer
	for k := range m {
		b.WriteString(k + "\x00")
	}
	return w.replace("older", b.Bytes())
}

// alone runs F while no other program or command works on the directory, or says errBusy
func (w *work) alone(f func() error) error {
	if err := os.Mkdir(w.path(own), 0o700); err != nil && !errors.Is(err, fs.ErrExist) {
		return err
	}
	l, err := os.OpenFile(w.path(own+"/lock"), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return err
	}
	defer l.Close()
	if err := lock(l, syscall.F_WRLCK); err == errBusy {
		return err
	} else if err != nil {
		slog.Warn("the directory has no locks: with more than one node this work may be done twice", "error", err)
	}
	for _, x := range []string{"take*", "probe*"} { // what one that died left behind
		left, _ := filepath.Glob(w.path(own + "/" + x))
		for _, l := range left {
			os.Remove(l)
		}
	}
	return f()
}

// unread is what walk could not read. HARD: it is not known what is there (a directory, a file's own entry), so nothing may be taken for deleted.
type unread struct {
	n    int
	hard bool
	err  error
	what []string // where it is hard: keys, a directory's with a / at the end
}

func (u *unread) Error() string {
	return fmt.Sprintf("%d files or directories here cannot be read (%v): look at their owner and rights", u.n, u.err)
}

// walk calls F for every upload in the directory, all of them; what cannot be read, F's own errors too, is in the *unread at the end
func (w *work) walk(f func(key string, i fs.FileInfo) error) error {
	u := &unread{}
	bad := func(hard bool, p string, err error) {
		if hard {
			rel, _ := filepath.Rel(w.dir, p)
			u.what = append(u.what, filepath.ToSlash(rel))
		}
		u.n, u.hard = u.n+1, u.hard || hard
		if u.err == nil {
			u.err = bare(err)
		}
	}
	err := filepath.WalkDir(w.dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			if p == w.dir {
				return bare(err)
			}
			if !errors.Is(err, fs.ErrNotExist) { // else deleted meanwhile
				bad(true, p, err)
				if d != nil && d.IsDir() {
					u.what[len(u.what)-1] += "/"
				}
			}
			if d != nil && d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		rel, _ := filepath.Rel(w.dir, p)
		if d.IsDir() {
			if rel == own || rel == board || rel == "lost+found" { // (a disk's root has it, and it is root's alone)
				return fs.SkipDir
			}
			return nil
		}
		if !d.Type().IsRegular() || !w.isKey(filepath.ToSlash(rel)) {
			return nil
		}
		i, err := d.Info()
		if err == nil {
			if err = f(filepath.ToSlash(rel), i); err != nil && !errors.Is(err, fs.ErrNotExist) {
				bad(false, p, err)
			}
		} else if !errors.Is(err, fs.ErrNotExist) {
			bad(true, p, err)
		}
		return nil
	})
	if err == nil && u.n > 0 {
		return u
	}
	return err
}

func (w *work) kindAt(key, id string, size int64) (kind, error) {
	if size < least {
		return whole, nil
	}
	f, err := os.Open(w.path(key))
	if err != nil {
		return whole, err
	}
	defer f.Close()
	k, err := kindOf(f, id, key, size)
	w.mu.Lock()
	defer w.mu.Unlock()
	if k == doubtful && err == nil && w.passed[key] {
		k = passed
	}
	return k, err
}

const idKey = own + "/id"

func (w *work) bucketID(ctx context.Context) (string, error) {
	a, err := w.st.get(ctx, idKey, 0, 0)
	if err == errGone {
		return "", nil
	} else if err != nil {
		return "", err
	}
	defer a.Body.Close()
	b, err := io.ReadAll(io.LimitReader(a.Body, 100))
	if err == nil && len(b) != 64 {
		err = errors.New("the bucket's id is none")
	}
	return string(b), err
}

// snapshot notes the files there are now: they stay where they are until the operator moves them
func (w *work) snapshot() error {
	old := map[string]bool{}
	err := w.walk(func(key string, _ fs.FileInfo) error { old[key] = true; return nil })
	var u *unread
	if errors.As(err, &u) { // what cannot be read stays too; the rounds say it
		for _, key := range u.what {
			old[key] = true
		}
	} else if err != nil {
		return err
	}
	return w.saveOlder(old)
}

// doubts counts the files here that are hollow and not by ID's mark: nothing may be begun over them that would make them pass for content
func (w *work) doubts(id string) (n int, err error) {
	err = w.walk(func(key string, i fs.FileInfo) error {
		k, err := w.kindAt(key, id, i.Size())
		if k == doubtful && err == nil {
			n++
		}
		return err
	})
	return n, err
}

// belong makes sure that the directory and the bucket are each other's; until they are, nothing is copied, made hollow or deleted
func (w *work) belong(ctx context.Context) (*state, error) {
	s, err := w.load()
	if err != nil {
		return nil, err
	}
	if s == nil { // the first of the programs over this directory, on whichever node
		was, err := os.ReadFile(w.path(ended))
		if err != nil && !errors.Is(err, fs.ErrNotExist) {
			return nil, err
		}
		s = &state{Was: string(was)}
		if err := w.snapshot(); err != nil {
			return nil, err
		}
		if err := w.save(s); err != nil {
			return nil, err
		}
	}
	if err := os.Remove(w.path(ended)); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return s, err
	}
	if s.ID == "" { // (a bucket that is gone is not made anew: it would be an empty one)
		if err := w.st.bucketReady(ctx); err != nil {
			return s, err
		}
	}
	id, err := w.bucketID(ctx)
	switch {
	case err != nil:
		return s, err
	case s.ID != "" && id == s.ID:
		return s, nil
	case slices.Contains(s.Old, id):
		return s, errors.New("this is the store that was given up with `anew`: `take` takes it back")
	case s.ID != "":
		return s, errors.New(w.st.where() + " is not the one these files went to: give back the endpoint and the bucket there were, or copy that bucket whole into this one. Lost for good, and no backup: `anew`")
	case id != "" && id == s.Was: // ours before UPLOAD_STORE=local. A new id: what was deleted here since then goes from it like any other, and no backup from that time is taken for the state of today
		id = ""
	case id != "" && id != s.New:
		return s, errors.New("the bucket holds files this directory does not know (it is new, lost or restored): `take` makes it know them")
	case id == "":
		n := 0
		if err := w.st.list(ctx, func(string, object) { n++ }); err != nil {
			return s, err
		}
		if n > 0 {
			return s, errors.New("the bucket holds files another program put there: `take` takes them over; or name an empty bucket")
		}
	}
	if id == "" {
		looks, err := w.doubts("")
		var u *unread
		if err != nil && !errors.As(err, &u) { // (one that cannot be read now is 503 for ever if it is one)
			return s, err
		}
		if looks > 0 {
			return s, fmt.Errorf("%d files here are hollow and "+w.st.where()+" is not the bucket they went to. Lost for good, and no backup: `anew`. No store ever had them, somebody uploaded them so: `pass`", looks)
		}
		if id, err = w.newID(s); err != nil {
			return s, err
		}
	}
	return s, w.adopt(ctx, s, id)
}

func (w *work) newID(s *state) (string, error) {
	if s.New == "" {
		b := make([]byte, 32)
		rand.Read(b)
		s.New = hex.EncodeToString(b)
	}
	return s.New, w.save(s)
}

// adopt gives the directory and the bucket one id
func (w *work) adopt(ctx context.Context, s *state, id string) error {
	if id == s.New { // of our making: the bucket has it first
		h := sha256.Sum256([]byte(id))
		if err := w.st.put(ctx, idKey, strings.NewReader(id), int64(len(id)), hex.EncodeToString(h[:]), time.Now()); err != nil {
			return err
		}
	}
	s.ID, s.New, s.Was, s.Missing, s.Confirmed = id, "", "", nil, nil
	if err := w.save(s); err != nil {
		return err
	}
	w.setID(id)
	return nil
}

// copy stores a file that is whole, and lets nobody make it hollow meanwhile
func (w *work) copy(ctx context.Context, key string) error {
	f, err := os.Open(w.path(key))
	if err != nil {
		return err
	}
	defer f.Close()
	if lock(f, syscall.F_RDLCK) == errBusy {
		return nil // it is being made hollow: the store has it
	}
	return w.store(ctx, f, key)
}

func (w *work) store(ctx context.Context, f *os.File, key string) error {
	i, err := f.Stat()
	if err != nil {
		return err
	}
	if k, err := kindOf(f, w.getID(), key, i.Size()); err != nil || k != whole {
		return err
	}
	h := sha256.New()
	if n, err := io.Copy(h, io.NewSectionReader(f, 0, i.Size())); err != nil || n != i.Size() {
		return fmt.Errorf("it changed while it was read (%v)", err)
	}
	return w.st.put(ctx, key, io.NewSectionReader(f, 0, i.Size()), i.Size(), hex.EncodeToString(h.Sum(nil)), i.ModTime())
}

// toHollow reads the copy back, compares it byte for byte with the file, and only then makes the file hollow. errBusy: somebody reads it, another time.
func (w *work) toHollow(ctx context.Context, id, key string) error {
	f, err := os.OpenFile(w.path(key), os.O_RDWR, 0)
	if err != nil {
		return err
	}
	defer f.Close()
	if err := lock(f, syscall.F_WRLCK); err != nil {
		return err
	}
	i, err := f.Stat()
	if err != nil {
		return err
	}
	if k, err := kindOf(f, id, key, i.Size()); err != nil || k != whole {
		return err
	}
	ctx, cancel := bound(ctx, i.Size())
	defer cancel()
	a, err := w.st.get(ctx, key, 0, 0)
	if err != nil {
		return err
	}
	defer a.Body.Close()
	same, err := equal(a.Body, io.NewSectionReader(f, 0, i.Size()))
	if err != nil {
		return err
	}
	if j, err := f.Stat(); err != nil || j.Size() != i.Size() || !j.ModTime().Equal(i.ModTime()) {
		return errBusy
	}
	if !same {
		slog.Warn("the copy in the store is not the file: it is copied again", "file", name(key))
		return w.store(ctx, f, key)
	}
	return makeHollow(f, id, key, i.Size(), i.ModTime())
}

func equal(a, b io.Reader) (bool, error) {
	x, y := make([]byte, 1<<16), make([]byte, 1<<16)
	for {
		n, e := io.ReadFull(a, x)
		m, d := io.ReadFull(b, y)
		if e != nil && e != io.EOF && e != io.ErrUnexpectedEOF {
			return false, e
		}
		if d != nil && d != io.EOF && d != io.ErrUnexpectedEOF {
			return false, d
		}
		if n != m || !bytes.Equal(x[:n], y[:m]) {
			return false, nil
		}
		if e != nil {
			return true, nil
		}
	}
}

// round goes through all files and all objects once
func (w *work) round(ctx context.Context) error {
	return w.alone(func() error {
		s, err := w.belong(ctx)
		if s == nil {
			return err
		}
		c := counts{NoHoles: w.canHollow()}
		if err == nil {
			err = w.compare(ctx, s, &c)
		}
		if err != nil {
			c.Problem = err.Error()
			if c.Objects == 0 { // it did not come to the counting
				w.count(s, &c)
			}
			slog.Error("the round stopped", "problem", err)
		}
		c.At = time.Now().Unix()
		s.Last = c
		if e := w.save(s); err == nil {
			err = e
		}
		return err
	})
}

func (c *counts) add(k kind, local bool, size int64) {
	switch {
	case k == doubtful:
		c.Strange++
	case k == passed:
		c.Passed++
	case k != whole:
		c.Hollow, c.HollowBytes = c.Hollow+1, c.HollowBytes+size
	case local:
		c.Local, c.LocalBytes = c.Local+1, c.LocalBytes+size
		fallthrough
	default:
		c.Whole, c.WholeBytes = c.Whole+1, c.WholeBytes+size
	}
}

func (w *work) count(s *state, c *counts) {
	*c = counts{Problem: c.Problem, NoHoles: c.NoHoles, Missing: c.Missing}
	old, _ := w.older()
	_ = w.walk(func(key string, i fs.FileInfo) error {
		if k, err := w.kindAt(key, s.ID, i.Size()); err == nil {
			c.add(k, isOld(old, key), i.Size())
		}
		return nil
	})
}

// isLocal: an error about this one file, not about the store
func isLocal(err error) bool {
	var p *fs.PathError
	return errors.As(err, &p)
}

func (w *work) compare(ctx context.Context, s *state, c *counts) error {
	old, err := w.older()
	if err != nil {
		return err
	}
	objects := map[string]object{}
	if err := w.st.list(ctx, func(k string, o object) {
		if w.isKey(k) {
			objects[k] = o
		}
	}); err != nil {
		return err
	}
	c.Objects = int64(len(objects))
	now, away := time.Now(), error(nil)
	err = w.walk(func(key string, i fs.FileInfo) error {
		o, have := objects[key]
		delete(objects, key)
		k, err := w.kindAt(key, s.ID, i.Size())
		if err != nil {
			return err
		}
		have = have && o.size == i.Size()
		switch {
		case k == doubtful || k == passed:
		case k != whole:
			if !have {
				c.Lost++
				slog.Error("a hollow file is not in the store: its content is lost unless the store gets it back", "file", name(key))
			}
		case isOld(old, key) || ctx.Err() != nil:
		case !have:
			// one written to a moment ago may still be on its way in (the server gives up on a silent sender sooner)
			if now.Sub(i.ModTime()) < w.settle {
				c.Waiting++
			} else if away != nil {
				c.Waiting++
			} else if err := w.copy(ctx, key); isLocal(err) {
				return err
			} else if err != nil {
				c.Waiting++
				away = bare(err)
			}
		case c.NoHoles == "" && away == nil && i.Size() >= least && now.Sub(o.mod) > w.keep:
			err := w.toHollow(ctx, s.ID, key)
			if err == nil {
				k, _ = w.kindAt(key, s.ID, i.Size())
			} else if isLocal(err) {
				return err
			} else if err != errBusy {
				slog.Warn("a file stays whole", "file", name(key), "error", bare(err))
				away = bare(err)
			}
		}
		c.add(k, isOld(old, key), i.Size())
		return nil
	})
	var u *unread
	if errors.As(err, &u) && !u.hard { // each of them is there, whatever is in it
		err = nil
	}
	if err == nil {
		err = away
	}
	if err == nil {
		err = ctx.Err()
	}
	if err == nil {
		err = w.sweep(ctx, s, c, objects)
	}
	if err == nil && u != nil {
		return u
	}
	return err
}

// sweep takes out of the store what the server has deleted: missing here for a day, looked for again, never more than a few at once unless the operator says so
func (w *work) sweep(ctx context.Context, s *state, c *counts, objects map[string]object) error {
	c.Missing = int64(len(objects))
	now, was, may := time.Now(), s.Missing, s.Confirmed
	s.Missing, s.Confirmed = map[string]int64{}, map[string]bool{}
	for key := range objects {
		s.Missing[key] = now.Unix()
		if since := was[key]; since > 0 {
			s.Missing[key] = since
		}
		if may[key] {
			s.Confirmed[key] = true
		}
	}
	few := max(10, c.Objects/50)
	many := c.Missing-int64(len(s.Confirmed)) > few
	n := 0
	for key := range objects {
		if now.Sub(time.Unix(s.Missing[key], 0)) < w.gone || many && !s.Confirmed[key] {
			continue
		}
		// the second look: the directory is still ours, and the file is still not there
		if t, err := w.load(); err != nil || t == nil || t.ID != s.ID {
			return errors.New("the directory changed under this round")
		}
		if _, err := os.Lstat(w.path(key)); !errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err := w.st.remove(ctx, key); err != nil && err != errGone {
			return err
		}
		delete(s.Missing, key)
		delete(s.Confirmed, key)
		c.Missing--
		c.Objects--
		n++
	}
	if n > 0 {
		slog.Info("taken out of the store: files the server had deleted", "files", n)
	}
	if many {
		return fmt.Errorf("%d of the store's %d files are not here any more. If their owners deleted them, say `confirm`; if the directory lost them, say `take`. None of them is deleted from the store until then", c.Missing-int64(len(s.Confirmed)), c.Objects)
	}
	return nil
}

// copier copies what has just come in. What fails it tries again; what is forgotten by a restart a round finds, once it is old enough to be whole.
func (w *work) copier(ctx context.Context) {
	for {
		select {
		case <-ctx.Done():
			return
		case key := <-w.copies:
			err := errors.New("the directory and the bucket are not each other's yet")
			if s, e := w.load(); e == nil && s != nil && s.ID != "" {
				err = w.copy(ctx, key)
			}
			if err != nil && !errors.Is(err, fs.ErrNotExist) {
				slog.Warn("not copied yet, it stays on the disk and is tried again", "file", name(key), "error", bare(err))
				time.AfterFunc(w.each, func() { w.came(key) })
			}
		}
	}
}

func (w *work) came(key string) {
	select {
	case w.copies <- key:
	default: // more than ten thousand: the rounds do it
	}
}

// --- the operator's commands

// confirm lets go of what is missing now, by name: what goes missing later is asked about again
func (w *work) confirm(say func(string, ...any)) error {
	s, err := w.load()
	if err != nil {
		return err
	}
	if s == nil || len(s.Missing) == 0 {
		return errors.New("nothing is missing, by the last look at all")
	}
	s.Confirmed = map[string]bool{}
	for key := range s.Missing {
		s.Confirmed[key] = true
	}
	say("%d files that are not here any more go from the store, each once it has been missing for %s", len(s.Confirmed), w.gone)
	return w.save(s)
}

// off ends it, when nothing is hollow: what is ours in the directory goes, and the server may give out its files again. For
// a directory that does not say it was ours it fails: that may be one that is not mounted.
func (w *work) off() error {
	s, err := w.load()
	if err != nil {
		return err
	}
	if s == nil && w.hasEnded() {
		return nil
	}
	if s == nil {
		return errors.New("this directory has no trace of the store: is it the uploads' directory, is it mounted?")
	}
	n := 0
	err = w.walk(func(key string, i fs.FileInfo) error {
		k, err := w.kindAt(key, s.ID, i.Size())
		if k == hollow || k == doubtful {
			n++
		}
		return err
	})
	if err != nil {
		return err
	}
	if n > 0 {
		return fmt.Errorf("the content of %d files is in the store alone", n)
	}
	// broken off before the state is gone it has not ended, whatever the other file says
	if err := os.WriteFile(w.path(ended), []byte(cmp.Or(s.ID, s.Was)), 0o600); err != nil {
		return err
	}
	syscall.Sync()
	if err := os.Remove(w.path(own + "/state")); err != nil {
		return err
	}
	return os.RemoveAll(w.path(own))
}

func (w *work) hasEnded() bool {
	_, err := os.Stat(w.path(ended))
	return err == nil
}

// toS3 moves the files from before UPLOAD_STORE=s3. Broken off, it goes on where it was.
func (w *work) toS3(ctx context.Context, rate int64, say func(string, ...any)) error {
	s, err := w.belong(ctx)
	if err != nil {
		return err
	}
	old, err := w.older()
	if err != nil {
		return err
	}
	var keys []string
	sizes := map[string]int64{}
	total := int64(0)
	err = w.walk(func(key string, i fs.FileInfo) error {
		if k, err := w.kindAt(key, s.ID, i.Size()); err == nil && k == whole && isOld(old, key) {
			keys, total, sizes[key] = append(keys, key), total+i.Size(), i.Size()
		}
		return nil
	})
	if err != nil {
		return err
	}
	sort.Strings(keys)
	noHoles := w.canHollow()
	say("%d files, %s, go to the store, at %s a second at most%s", len(keys), human(total), human(rate), map[bool]string{true: "; their room on the disk is not freed: " + noHoles}[noHoles != ""])
	start, n, done, gone := time.Now(), 0, int64(0), 0
	for at, key := range keys {
		size, err := w.st.size(ctx, key)
		if err == errGone || err == nil && size != sizes[key] {
			err = w.copy(ctx, key)
		}
		if err == nil && noHoles == "" && sizes[key] >= least {
			if err = w.toHollow(ctx, s.ID, key); err == errBusy {
				err = nil // somebody reads it now: a round makes it hollow
			}
		}
		if errors.Is(err, fs.ErrNotExist) {
			gone++
		} else if err != nil {
			_ = w.saveOlder(old)
			return fmt.Errorf("stopped after %d files (%w): say it again to go on", n, err)
		} else {
			n, done = n+1, done+sizes[key]
		}
		delete(old, key)
		if at%500 == 499 {
			if err := w.saveOlder(old); err != nil {
				return err
			}
			say("%d files, %s", n, human(done))
		}
		select {
		case <-ctx.Done():
			_ = w.saveOlder(old)
			return ctx.Err()
		case <-time.After(time.Until(start.Add(time.Duration(float64(done) / float64(rate) * float64(time.Second))))):
		}
	}
	if err := w.saveOlder(map[string]bool{}); err != nil {
		return err
	}
	in, inBytes := 0, int64(0)
	if err := w.st.list(ctx, func(k string, o object) {
		if size, ok := sizes[k]; ok && size == o.size {
			in, inBytes = in+1, inBytes+o.size
		}
	}); err != nil {
		return err
	}
	say("done: %d files, %s, moved; %d were deleted meanwhile; the store has %d of them, %s", n, human(done), gone, in, human(inBytes))
	if in < n {
		return errors.New("the store has fewer than were moved: look at `status` after the next round")
	}
	return nil
}

// take makes a hollow file for each object that has none here: a lost directory made again, or another program's bucket taken over.
func (w *work) take(ctx context.Context, say func(string, ...any)) error {
	s, err := w.belong(ctx)
	if s == nil {
		return err
	}
	id, err := w.bucketID(ctx)
	if err != nil {
		return err
	}
	if s.ID != "" && id != s.ID {
		if !slices.Contains(s.Old, id) {
			return errors.New(w.st.where() + " is not the one these files went to")
		}
		if n, err := w.doubts(id); err != nil {
			return err
		} else if n > 0 {
			return fmt.Errorf("%d files have gone to the newer store since `anew`, and would be lost with it", n)
		}
		s.Old, s.ID = append(s.Old, s.ID), "" // back to the store that was given up
	}
	if s.ID != "" { // what is missing is looked for from now on: broken off, a day is left to say it again
		s.Missing, s.Confirmed = nil, nil
		if err := w.save(s); err != nil {
			return err
		}
	} else if n, err := w.doubts(cmp.Or(id, s.New)); err != nil {
		return err
	} else if n > 0 {
		return fmt.Errorf("%d files here are hollow, and "+w.st.where()+" is not the one they went to. Name the right one; is it lost for good, and no backup: `anew`. No store ever had them, somebody uploaded them so: `pass`", n)
	}
	if id == "" { // the marks need the id; the bucket gets it when all is done
		if id, err = w.newID(s); err != nil {
			return err
		}
	}
	type item struct {
		key string
		object
	}
	jobs, others := make(chan item, 1000), 0
	var wg sync.WaitGroup
	var mu sync.Mutex
	made, had, failed, bytes := 0, 0, 0, int64(0)
	for range 16 {
		wg.Go(func() {
			for j := range jobs {
				err := w.makeFrom(ctx, id, j.key, j.object)
				mu.Lock()
				switch {
				case err == nil:
					made, bytes = made+1, bytes+j.size
					if made%5000 == 0 {
						say("%d files made", made)
					}
				case errors.Is(err, fs.ErrExist):
					had++
				default:
					if failed++; failed < 10 {
						say("%s: %v", name(j.key), bare(err))
					}
				}
				mu.Unlock()
			}
		})
	}
	err = w.st.list(ctx, func(k string, o object) {
		if w.isKey(k) {
			jobs <- item{k, o}
		} else if k != idKey {
			others++
		}
	})
	close(jobs)
	wg.Wait()
	say("%d files made, %s; %d were here; %d objects are no uploads of %s and are left alone", made, human(bytes), had, others, w.server)
	if err != nil {
		return err
	}
	if failed > 0 {
		return fmt.Errorf("%d files could not be made: say it again", failed)
	}
	if s.ID != "" {
		return nil
	}
	syscall.Sync() // the marks are on the disk before the id says that they count
	return w.adopt(ctx, s, id)
}

// anew gives up a store that is lost for good: the hollow files, whose content was there alone, go, and an empty bucket
// becomes this directory's. LOST is the operator's word for it, the number of those files; without it, it is only said.
func (w *work) anew(ctx context.Context, lost int, say func(string, ...any)) error {
	s, err := w.load()
	if err != nil {
		return err
	}
	if s == nil {
		return errors.New("there is nothing to give up")
	}
	if there, err := w.st.bucketThere(ctx); err != nil {
		return err
	} else if !there {
		return errors.New("there is no " + strings.TrimPrefix(w.st.where(), "the ") + ". Is it the right name? Then make it there, empty")
	}
	id, err := w.bucketID(ctx)
	if err != nil {
		return err
	}
	if id != "" && id == s.ID {
		return errors.New(w.st.where() + " is there, and it is the one these files went to. Nothing is given up")
	}
	n := 0
	if err := w.st.list(ctx, func(string, object) { n++ }); err != nil {
		return err
	}
	if n > 0 {
		return errors.New(w.st.where() + " is not empty, so it may be the store or a backup of it: `take` makes its files known. To begin anew name an empty bucket")
	}
	var gone []string
	size := int64(0)
	err = w.walk(func(key string, i fs.FileInfo) error {
		k, err := w.kindAt(key, s.ID, i.Size())
		if err == nil && (k == hollow || k == doubtful) {
			gone, size = append(gone, key), size+i.Size()
		}
		return err
	})
	if err != nil {
		return err
	}
	if s.ID == "" && len(gone) == 0 {
		return errors.New("there is nothing to give up")
	}
	if lost != len(gone) {
		say("The content of %d files (%s) was in the lost store alone. To begin anew is to give them up: their links are dead then, and the room they take in people's quotas is free. All other files stay and go to the new store, "+w.st.where()+". Is that the one you mean?", len(gone), human(size))
		return fmt.Errorf("a backup of the bucket brings them back, this does not. If there is none, say it with their number: LOST=%d", len(gone))
	}
	// the files first and the id last: broken off, it is begun again, and no hollow file is left that no id knows
	for _, key := range gone {
		if err := os.Remove(w.path(key)); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		if dir := filepath.Dir(w.path(key)); dir != w.dir {
			_ = os.Remove(dir) // its own directory, with ejabberd; one with something in it stays
		}
	}
	syscall.Sync()
	if s.ID != "" {
		s.Old = append(s.Old, s.ID)
	}
	s.ID, s.New, s.Missing, s.Confirmed = "", "", nil, nil
	if err := w.save(s); err != nil {
		return err
	}
	if _, err := w.belong(ctx); err != nil {
		return err
	}
	say("done: %d files given up; the bucket is this deployment's store from now on, and the next round fills it", len(gone))
	return nil
}

// pass: the files that look hollow and are not by our mark never went to a store, somebody uploaded them with a mark in them.
// They stay as they are, are given out to nobody, and count as neither hollow nor lost. COUNT is the operator's word for it.
func (w *work) pass(count int, say func(string, ...any)) error {
	s, err := w.load()
	if err != nil {
		return err
	}
	if s == nil {
		return errors.New("there was no round yet")
	}
	var found []string
	err = w.walk(func(key string, i fs.FileInfo) error {
		k, err := w.kindAt(key, s.ID, i.Size())
		if err == nil && k == doubtful {
			found = append(found, key)
		}
		return err
	})
	if err != nil {
		return err
	}
	if len(found) == 0 {
		return errors.New("there are none")
	}
	if count != len(found) {
		say("%d files look hollow and are not by this store's mark:", len(found))
		for n, key := range found {
			if n == 20 {
				say("  ...")
				break
			}
			say("  %s", name(key))
		}
		say("If the uploads' directory was ever used with another store, or put back from such a time, their content is there: name that store, or put the right directory back. If not, somebody uploaded them so. To pass them over deletes nothing: they are given out to nobody, as now, and are in nobody's way.")
		return fmt.Errorf("say it with their number: COUNT=%d", len(found))
	}
	if s.Passed == nil {
		s.Passed = map[string]bool{}
	}
	for _, key := range found {
		s.Passed[key] = true
	}
	say("done: %d files are passed over", len(found))
	return w.save(s)
}

func (w *work) empty(key string, size int64) bool {
	f, err := os.Open(w.path(key))
	if err != nil {
		return false
	}
	defer f.Close()
	zeros, err := blank(f, page, size)
	return err == nil && zeros
}

func (w *work) makeFrom(ctx context.Context, id, key string, o object) error {
	if i, err := os.Lstat(w.path(key)); err == nil {
		// nothing in it but zeros behind its first page: the power went while an earlier run made it, a hole without a mark.
		// (Were it somebody's file of zeros, the store's is the same one.)
		if i.Size() != o.size || o.size < least || !w.empty(key, o.size) {
			return fs.ErrExist
		}
		os.Remove(w.path(key))
	}
	n := o.size
	if n >= least {
		n = page
	}
	f, err := os.CreateTemp(w.path(own), "take")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	mod := o.mod
	ctx, cancel := bound(ctx, n)
	defer cancel()
	if o.size > 0 {
		a, err := w.st.get(ctx, key, 0, n)
		if err != nil {
			return err
		}
		defer a.Body.Close()
		var t int64
		if _, err := fmt.Sscan(a.Header.Get("X-Amz-Meta-Mtime"), &t); err == nil && t > 0 {
			mod = time.Unix(t, 0)
		}
		if _, err := io.CopyN(f, a.Body, n); err != nil {
			return err
		}
	}
	if o.size >= least {
		if err := f.Truncate(o.size); err != nil {
			return err
		}
		if _, err := f.WriteAt(mark(id, key, o.size), page); err != nil {
			return err
		}
	}
	if err := errors.Join(f.Chmod(0o644), times(f, mod)); err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(w.path(key)), 0o755); err != nil {
		return err
	}
	return os.Link(f.Name(), w.path(key)) // never over a file that is there
}

func human(n int64) string {
	if n < 0 {
		n = 0
	}
	for _, u := range []struct {
		s string
		n int64
	}{{"GiB", 1 << 30}, {"MiB", 1 << 20}, {"KiB", 1 << 10}} {
		if n >= u.n {
			return fmt.Sprintf("%.1f %s", float64(n)/float64(u.n), u.s)
		}
	}
	return fmt.Sprintf("%d bytes", n)
}
