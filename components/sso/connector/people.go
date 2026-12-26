// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"cmp"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base32"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
)

// Keys are derived from the one key in state/<domain>/sso/key: one for the
// passwords, one for what is sealed. ID names the key, and gives nothing
// of it away.
type Keys struct {
	ID       string
	password []byte
	aead     cipher.AEAD
}

func NewKeys(master string) (*Keys, error) {
	if len(master) < 32 {
		return nil, errors.New("the key has fewer than 32 characters")
	}
	block, err := aes.NewCipher(mac([]byte(master), "seal"))
	if err != nil {
		return nil, err
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	return &Keys{ID: hex.EncodeToString(mac([]byte(master), "id")[:4]), password: mac([]byte(master), "password"), aead: aead}, nil
}

// mac takes parts that cannot run into each other: each with its length.
func mac(key []byte, parts ...string) []byte {
	h := hmac.New(sha256.New, key)
	for _, p := range parts {
		binary.Write(h, binary.BigEndian, uint32(len(p)))
		h.Write([]byte(p))
	}
	return h.Sum(nil)
}

// Password is the person's password for every program: 120 bits, in small
// letters and digits, the same at each visit until the count goes up.
func (k *Keys) Password(p *Person) string {
	sum := mac(k.password, p.Issuer, p.Subject, fmt.Sprint(p.Count))
	t := strings.ToLower(base32.StdEncoding.EncodeToString(sum[:15]))
	return strings.Join([]string{t[:6], t[6:12], t[12:18], t[18:]}, "-")
}

// Seal and Unseal: purpose keeps what was sealed for one use from another.
func (k *Keys) Seal(purpose string, what []byte) string {
	nonce := make([]byte, k.aead.NonceSize())
	rand.Read(nonce)
	return base64.RawURLEncoding.EncodeToString(k.aead.Seal(nonce, nonce, what, []byte(purpose)))
}

func (k *Keys) Unseal(purpose, sealed string) ([]byte, error) {
	b, err := base64.RawURLEncoding.DecodeString(sealed)
	n := k.aead.NonceSize()
	if err != nil || len(b) < n {
		return nil, errors.New("not sealed here")
	}
	return k.aead.Open(nil, b[:n], b[n:], []byte(purpose))
}

// Who shut an account.
const (
	byProvider = "provider"
	byOperator = "operator"
)

// Person is all that is kept of one: who it is at the provider (issuer and
// subject), and the account.
type Person struct {
	Issuer  string    `json:"issuer"`
	Subject string    `json:"subject"`
	Name    string    `json:"name"`             // the account's, before the @
	Count   int       `json:"count"`            // of the password: when it was made (nextCount)
	Key     string    `json:"key"`              // the ID of the key its password is of
	Holder  string    `json:"holder,omitempty"` // whose it is for the disk, when that is not of this issuer and subject (holder)
	Named   bool      `json:"named,omitempty"`  // the provider's identifier is made of the name (ofTheName)
	Made    int       `json:"made,omitempty"`   // when the account was made here; 0: it was there, and is linked
	Handed  bool      `json:"handed,omitempty"` // an account that was there, given to them by the operator, not proven theirs by the code
	Making  bool      `json:"making,omitempty"` // the account is being made: not yet theirs
	Linked  bool      `json:"linked,omitempty"` // by the operator, and the person has not come yet
	Shut    string    `json:"shut,omitempty"`   // "", byProvider or byOperator
	Why     string    `json:"why,omitempty"`    // it is shut, for the operator
	ShutAt  time.Time `json:"shut_at,omitzero"`
	Told    bool      `json:"told,omitempty"`   // the server has been told of Shut
	Refresh string    `json:"refresh"`          // the provider's refresh token, sealed
	Checked time.Time `json:"checked"`          // when the provider last said yes
	Refused time.Time `json:"refused,omitzero"` // since then it said no

	Limits map[string]Limit `json:"limits,omitempty"` // of files and of messages, where the provider says them; never changed in place
}

// nextCount is the time, so that no password comes back, also when the
// person was forgotten and is met again.
func nextCount(was int) int { return max(was+1, int(time.Now().Unix())) }

// Mark names the person's password without giving it away: another mark,
// another password or another person. The disk ends its sessions by it.
func (k *Keys) Mark(p *Person) string {
	return hex.EncodeToString(mac(k.password, "mark", p.Issuer, p.Subject, fmt.Sprint(p.Count))[:8])
}

// holder names the person to the disk: the same whatever the password or our
// key, and another for another person who has the name. By it nobody gets the
// files of who had the name before. Who comes from another provider and
// linked their account by the code in chat is the person they were.
func (p *Person) holder() string {
	return cmp.Or(p.Holder, hex.EncodeToString(mac([]byte("holder"), p.Issuer, p.Subject))[:32])
}

// ofTheName says whether an identifier is made of the person's name, as at some
// providers with a directory behind them ("bob", "ldap|bob", "uid=bob,ou=people",
// and Dex's, which has it in base64). It is no lasting one: whoever is
// given the name there after them comes with the same.
func ofTheName(subject, name string, claims map[string]any) bool {
	names := []string{name}
	for _, c := range []string{"preferred_username", "email"} {
		v, _ := claims[c].(string)
		names = append(names, v, strings.SplitN(v, "@", 2)[0])
	}
	words := func(s string) []string {
		return append(strings.FieldsFunc(s, func(r rune) bool {
			return !(r == '.' || r == '_' || r == '-' || r >= '0' && r <= '9' || r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z')
		}), s)
	}
	in := words(subject)
	if b, err := base64.RawURLEncoding.DecodeString(strings.TrimRight(subject, "=")); err == nil {
		in = append(in, words(string(b))...)
	}
	return slices.ContainsFunc(in, func(w string) bool {
		return slices.ContainsFunc(names, func(n string) bool { return n != "" && strings.EqualFold(w, n) })
	})
}

// newPerson is somebody met for the first time, or linked by the operator.
// Whose identifier says no more than the name is another person each time
// they are met anew, for nobody can tell whether they are the same.
func newPerson(issuer, subject, name string, claims map[string]any) *Person {
	p := &Person{Issuer: issuer, Subject: subject, Name: name, Count: nextCount(0), Named: ofTheName(subject, name, claims)}
	if p.Named {
		p.Holder = nameHolder(p)
	}
	return p
}

func nameHolder(p *Person) string {
	return hex.EncodeToString(mac([]byte("holder"), p.Issuer, p.Subject, fmt.Sprint(p.Count)))[:32]
}

// doubt: the provider refused this name once, and nobody was shut for it (too
// many at once). Who comes by it now may be another person.
func (p *Person) doubt() bool { return p.Named && !p.Refused.IsZero() }

func (p *Person) key() string { return personKey(p.Issuer, p.Subject) }

func personKey(issuer, subject string) string {
	return hex.EncodeToString(mac([]byte("person"), issuer, subject))[:32]
}

// People are files, one a person, written whole and moved into place, so
// that a copy made at any moment (the backup) is good.
type People struct {
	dir string

	mu    sync.Mutex
	byKey map[string]*Person
	names map[string]string // name: key
	busy  map[string]*sync.Mutex
}

var errTaken = errors.New("the name belongs to another person")

func OpenPeople(dir string) (*People, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	s := &People{dir: dir, byKey: map[string]*Person{}, names: map[string]string{}, busy: map[string]*sync.Mutex{}}
	files, err := filepath.Glob(filepath.Join(dir, "*.json"))
	if err != nil {
		return nil, err
	}
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			return nil, err
		}
		p := new(Person)
		if err := json.Unmarshal(b, p); err != nil {
			return nil, fmt.Errorf("%s: %w", f, err)
		}
		if filepath.Base(f) != p.key()+".json" {
			return nil, fmt.Errorf("%s is the file of another person", f)
		}
		if k, ok := s.names[p.Name]; ok {
			return nil, fmt.Errorf("%s: the account %s has two persons, the other is %s.json", f, p.Name, k)
		}
		s.byKey[p.key()], s.names[p.Name] = p, p.key()
	}
	return s, nil
}

// Lock keeps two things from being done to one person at once.
func (s *People) Lock(key string) (unlock func()) {
	s.mu.Lock()
	m := s.busy[key]
	if m == nil {
		m = new(sync.Mutex)
		s.busy[key] = m
	}
	s.mu.Unlock()
	m.Lock()
	return m.Unlock
}

// Get gives a copy; nil when there is none.
func (s *People) Get(key string) *Person {
	s.mu.Lock()
	defer s.mu.Unlock()
	if p := s.byKey[key]; p != nil {
		c := *p
		return &c
	}
	return nil
}

func (s *People) ByName(name string) *Person {
	s.mu.Lock()
	key := s.names[name]
	s.mu.Unlock()
	return s.Get(key)
}

// All are the persons with an account, by name.
func (s *People) All() []*Person { return s.some(false) }

// Making are those of whom nobody knows yet whether the account was made.
func (s *People) Making() []*Person { return s.some(true) }

func (s *People) some(making bool) []*Person {
	s.mu.Lock()
	defer s.mu.Unlock()
	var all []*Person
	for _, p := range s.byKey {
		if p.Making == making {
			c := *p
			all = append(all, &c)
		}
	}
	slices.SortFunc(all, func(a, b *Person) int { return strings.Compare(a.Name, b.Name) })
	return all
}

// Put keeps p; errTaken when its name is another's.
func (s *People) Put(p *Person) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	key := p.key()
	if k, ok := s.names[p.Name]; ok && k != key {
		return errTaken
	}
	b, err := json.MarshalIndent(p, "", "  ")
	if err != nil {
		return err
	}
	if err := writeFile(filepath.Join(s.dir, key+".json"), b); err != nil {
		return err
	}
	if old := s.byKey[key]; old != nil && old.Name != p.Name {
		delete(s.names, old.Name)
	}
	c := *p
	s.byKey[key], s.names[p.Name] = &c, key
	return nil
}

func (s *People) Remove(p *Person) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	key := p.key()
	if err := os.Remove(filepath.Join(s.dir, key+".json")); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if s.names[p.Name] == key {
		delete(s.names, p.Name)
	}
	delete(s.byKey, key)
	return nil
}

func writeFile(path string, b []byte) error {
	f, err := os.OpenFile(path+".tmp", os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	_, err = f.Write(append(b, '\n'))
	if err == nil {
		err = f.Sync()
	}
	if e := f.Close(); err == nil {
		err = e
	}
	if err != nil {
		return err
	}
	if err := os.Rename(path+".tmp", path); err != nil {
		return err
	}
	d, err := os.Open(filepath.Dir(path))
	if err != nil {
		return err
	}
	defer d.Close()
	return d.Sync()
}
