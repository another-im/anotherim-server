package xmppauth

// THE RULE FOR ACCOUNT NAMES, one for this helper, the engine's milter and
// Dovecot: an account's name is 1 to 64 characters out of a-z, 0-9 and
// ! # $ % + - . = ^ _ ` { | } ~ (A-Z is read as a-z), with no dot at the
// start or the end and no two dots in a row.

import (
	"errors"
	"fmt"
	"strings"
	"unicode"
	"unicode/utf8"

	"golang.org/x/text/unicode/bidi"
	"golang.org/x/text/unicode/norm"
)

var (
	// ErrName is a mail address that is no account of ours.
	ErrName = errors.New("not an address of this domain that can be an account")
	// ErrPassword is a password two servers might read differently.
	ErrPassword = errors.New("a password that cannot be prepared")
)

// The rule's characters, and its length: that of a mail address's local part
// (RFC 5321). An XMPP name outside the rule can have no mailbox.
const (
	nameChars = "abcdefghijklmnopqrstuvwxyz0123456789!#$%+-.=^_`{|}~"
	maxName   = 64
)

const maxPassword = 1024

// PrepareName is the account's name in a mail address of domain, in lower
// case, by the rule at the top of this file.
func PrepareName(address, domain string) (string, error) {
	i := strings.LastIndexByte(address, '@')
	if i < 1 || i > maxName {
		return "", ErrName
	}
	for _, c := range []byte(address) {
		if c <= ' ' || c > '~' { // so that ToLower below knows ASCII only
			return "", ErrName
		}
	}
	name := strings.ToLower(address[:i])
	if strings.ToLower(address[i+1:]) != domain ||
		name[0] == '.' || name[len(name)-1] == '.' || strings.Contains(name, "..") {
		return "", ErrName
	}
	for _, c := range []byte(name) {
		if strings.IndexByte(nameChars, c) < 0 {
			return "", ErrName
		}
	}
	return name, nil
}

// PreparePassword is the password in the one form that SASLprep (RFC
// 4013), its successor (RFC 8265) and ejabberd's resourceprep all make of
// it. Where they differ or forbid, it is refused and not guessed at:
//
//   - characters with a compatibility form (ligatures, full-width letters,
//     the no-break space);
//   - control, format and private characters, and those unknown to Go;
//   - characters SASLprep drops (soft hyphen, joiners, variation
//     selectors, so also the emoji written with one);
//   - right-to-left text mixed with left-to-right letters, or not
//     beginning and ending in right-to-left ones.
//
// Everything else passes: all printable ASCII, and the letters of any
// script in their usual form. Accents written apart are put together.
func PreparePassword(p string) (string, error) {
	if p == "" || len(p) > maxPassword || !utf8.ValidString(p) {
		return "", ErrPassword
	}
	p = norm.NFC.String(p)
	if !norm.NFKC.IsNormalString(p) {
		return "", ErrPassword
	}
	var left, right, firstRight, lastRight bool
	for i, r := range p {
		if !unicode.IsPrint(r) || unicode.Is(unicode.Variation_Selector, r) {
			return "", ErrPassword
		}
		switch {
		case r == 0x034F, r == 0x1806, // dropped by SASLprep
			r == 0xFFFC, r == 0xFFFD, // forbidden by it
			0x2FF0 <= r && r <= 0x2FFB:
			return "", ErrPassword
		}
		props, _ := bidi.LookupRune(r)
		class := props.Class()
		lastRight = class == bidi.R || class == bidi.AL
		right = right || lastRight
		left = left || class == bidi.L
		if i == 0 {
			firstRight = lastRight
		}
	}
	if right && (left || !firstRight || !lastRight) {
		return "", ErrPassword
	}
	return p, nil
}

// ValidDomain takes a domain in lower case ASCII (an international one in
// its xn-- form), so that it needs no escaping in the stream's header.
func ValidDomain(d string) error {
	if d == "" || len(d) > 253 {
		return fmt.Errorf("%q is not a domain in lower case ASCII", d)
	}
	for _, c := range []byte(d) {
		if !('a' <= c && c <= 'z' || '0' <= c && c <= '9' || c == '.' || c == '-') {
			return fmt.Errorf("%q is not a domain in lower case ASCII", d)
		}
	}
	return nil
}
