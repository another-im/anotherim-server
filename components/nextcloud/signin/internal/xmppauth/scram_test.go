package xmppauth

import (
	"crypto/sha1"
	"crypto/sha256"
	"errors"
	"strings"
	"testing"
)

// The examples of RFC 5802 §5 and RFC 7677 §3.
func TestScramExamples(t *testing.T) {
	for _, c := range []struct {
		name                                   string
		sc                                     *scram
		first, serverFirst, final, serverFinal string
	}{{
		"SHA-1", newScram(sha1.New, "user", "pencil", "fyko+d2lbbFgONRv9qkxdawL"),
		"n,,n=user,r=fyko+d2lbbFgONRv9qkxdawL",
		"r=fyko+d2lbbFgONRv9qkxdawL3rfcNHYJY1ZVvWVs7j,s=QSXCR+Q6sek8bf92,i=4096",
		"c=biws,r=fyko+d2lbbFgONRv9qkxdawL3rfcNHYJY1ZVvWVs7j,p=v0X8v3Bz2T0CJGbJQyF0X+HI4Ts=",
		"v=rmF9pqV8S7suAoZWja4dJRkFsKQ=",
	}, {
		"SHA-256", newScram(sha256.New, "user", "pencil", "rOprNGfwEbeRWgbNEkqO"),
		"n,,n=user,r=rOprNGfwEbeRWgbNEkqO",
		"r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096",
		"c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ=",
		"v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=",
	}} {
		if got := c.sc.first(); got != c.first {
			t.Errorf("%s: first %q", c.name, got)
		}
		got, err := c.sc.final(c.serverFirst)
		if err != nil || got != c.final {
			t.Errorf("%s: final %q, %v", c.name, got, err)
		}
		if err := c.sc.verify(c.serverFinal); err != nil {
			t.Errorf("%s: %v", c.name, err)
		}
		for _, bad := range []string{"", "v=", "v=AAAA", "e=invalid-proof", "x" + c.serverFinal} {
			if err := c.sc.verify(bad); !errors.Is(err, ErrServerProof) {
				t.Errorf("%s: %q taken as the server's proof: %v", c.name, bad, err)
			}
		}
	}
}

func TestScramNameEscaped(t *testing.T) {
	if got := newScram(sha256.New, "a=b,c", "x", "N").first(); got != "n,,n=a=3Db=2Cc,r=N" {
		t.Errorf("%q", got)
	}
}

func TestScramBadChallenge(t *testing.T) {
	for _, in := range []string{
		"",
		"r=OTHER,s=QUJD,i=4096",                // not our nonce
		"r=N,s=QUJD,i=4096",                    // nothing of the server's own in it
		"m=x,r=Nabc,s=QUJD,i=4096",             // an extension we must understand
		"r=Nabc,s=,i=4096",                     // no salt
		"r=Nabc,s=!!,i=4096",                   // not base64
		"r=Nabc,s=QUJD",                        // no count
		"r=Nabc,s=QUJD,i=x",                    //
		"r=Nabc,s=QUJD,i=1",                    // too few to be worth it
		"r=Nabc,s=QUJD,i=999999999",            // would keep us busy for minutes
		"r=Nabc,s=QUJD,i=99999999999999999999", //
		"s=QUJD,r=Nabc,i=4096",                 // wrong order
		"r=N" + strings.Repeat("a", 2000) + ",s=QUJD,i=4096",
	} {
		sc := newScram(sha256.New, "user", "x", "N")
		if _, err := sc.final(in); !errors.Is(err, ErrServerScram) {
			t.Errorf("%.40q: %v", in, err)
		}
		if err := sc.verify("v="); !errors.Is(err, ErrServerProof) {
			t.Errorf("%.40q: verified after a bad challenge", in)
		}
	}
}
