package xmppauth

import (
	"crypto/hmac"
	"crypto/pbkdf2"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"hash"
	"io"
	"strconv"
	"strings"
)

var (
	// ErrServerScram is a SCRAM challenge that cannot be answered.
	ErrServerScram = errors.New("the XMPP server's SCRAM challenge is not usable")
	// ErrServerProof is a server that did not show that it knows the
	// password too.
	ErrServerProof = errors.New("the XMPP server did not prove that it knows the password")
)

// Bounds on what a server may ask of us.
const (
	maxServerFirst = 1024
	minIterations  = 4096 // RFC 5802, RFC 7677
	maxIterations  = 1_000_000
)

// scram is the client's side of one SCRAM exchange (RFC 5802) without
// channel binding, over prepared strings.
type scram struct {
	h        func() hash.Hash
	password string
	nonce    string
	bare     string // client-first-message-bare
	proof    []byte // the server's signature we expect
}

func newScram(h func() hash.Hash, name, password, nonce string) *scram {
	name = strings.NewReplacer("=", "=3D", ",", "=2C").Replace(name)
	return &scram{h: h, password: password, nonce: nonce, bare: "n=" + name + ",r=" + nonce}
}

func (s *scram) mac(key []byte, text string) []byte {
	m := hmac.New(s.h, key)
	io.WriteString(m, text)
	return m.Sum(nil)
}

// first is the client-first-message.
func (s *scram) first() string { return "n,," + s.bare }

// final answers the server-first-message with the client-final-message.
func (s *scram) final(serverFirst string) (string, error) {
	if len(serverFirst) > maxServerFirst {
		return "", ErrServerScram
	}
	parts := strings.Split(serverFirst, ",")
	if len(parts) < 3 {
		return "", ErrServerScram
	}
	nonce, okR := strings.CutPrefix(parts[0], "r=")
	salt64, okS := strings.CutPrefix(parts[1], "s=")
	count, okI := strings.CutPrefix(parts[2], "i=")
	if !okR || !okS || !okI || !strings.HasPrefix(nonce, s.nonce) || len(nonce) == len(s.nonce) {
		return "", ErrServerScram
	}
	salt, err := base64.StdEncoding.DecodeString(salt64)
	if err != nil || len(salt) == 0 {
		return "", ErrServerScram
	}
	n, err := strconv.Atoi(count)
	if err != nil || n < minIterations || n > maxIterations {
		return "", ErrServerScram
	}
	salted, err := pbkdf2.Key(s.h, s.password, salt, n, s.h().Size())
	if err != nil {
		return "", ErrServerScram
	}
	noProof := "c=biws,r=" + nonce // biws: "n,,"
	auth := s.bare + "," + serverFirst + "," + noProof
	clientKey := s.mac(salted, "Client Key")
	stored := s.h()
	stored.Write(clientKey)
	proof := make([]byte, len(clientKey))
	subtle.XORBytes(proof, clientKey, s.mac(stored.Sum(nil), auth))
	s.proof = s.mac(s.mac(salted, "Server Key"), auth)
	return noProof + ",p=" + base64.StdEncoding.EncodeToString(proof), nil
}

// verify checks the server-final-message.
func (s *scram) verify(serverFinal string) error {
	v, _, _ := strings.Cut(serverFinal, ",")
	v, ok := strings.CutPrefix(v, "v=")
	got, err := base64.StdEncoding.DecodeString(v)
	if !ok || err != nil || len(s.proof) == 0 || !hmac.Equal(got, s.proof) {
		return ErrServerProof
	}
	return nil
}
