package xmppauth

import (
	"errors"
	"strings"
	"testing"
)

func TestPrepareName(t *testing.T) {
	for in, want := range map[string]string{
		"ann@home.test":                        "ann",
		"Ann.B+c@HOME.test":                    "ann.b+c",
		"a=b@home.test":                        "a=b",
		"a.b.c@home.test":                      "a.b.c",
		".ann@home.test":                       "",
		"ann.@home.test":                       "",
		"a..b@home.test":                       "",
		"ann@example.org":                      "", // another domain
		"ann":                                  "", // no domain
		"@home.test":                           "",
		"a@b@home.test":                        "", // the rest are not in a JID's name
		"o'brien@home.test":                    "",
		"a b@home.test":                        "",
		"a/b@home.test":                        "",
		"<ann>@home.test":                      "",
		"ann\x00@home.test":                    "",
		"анна@home.test":                       "", // ASCII only
		"ann@\u212Aome.test":                   "",
		strings.Repeat("a", 65) + "@home.test": "",
	} {
		got, err := PrepareName(in, "home.test")
		if got != want || (err == nil) != (want != "") {
			t.Errorf("%q: %q, %v; want %q", in, got, err, want)
		}
		if err != nil && !errors.Is(err, ErrName) {
			t.Errorf("%q: %v is not ErrName", in, err)
		}
	}
}

// Every byte, against the one list that Dovecot's auth_username_chars and
// the engine's ValidLocal follow too.
func TestNameCharacters(t *testing.T) {
	const allowed = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%+-.=^_`{|}~"
	for c := range 256 {
		name := "a" + string([]byte{byte(c)}) + "b"
		got, err := PrepareName(name+"@home.test", "home.test")
		if want := strings.IndexByte(allowed, byte(c)) >= 0; (err == nil) != want {
			t.Errorf("%q: %q, %v; want allowed=%v", name, got, err, want)
		}
	}
}

func TestPreparePassword(t *testing.T) {
	for _, c := range []struct{ what, in, want string }{
		{"ASCII", `p, a=b "<&>`, `p, a=b "<&>`},
		{"Cyrillic", "пароль 1", "пароль 1"},
		{"composed", "caf\u00e9", "caf\u00e9"},
		{"decomposed becomes composed", "cafe\u0301", "caf\u00e9"},
		{"case kept", "ПаРоль", "ПаРоль"},
		{"emoji", "\U0001F600", "\U0001F600"},
		{"Hebrew", "\u05d0\u05d1", "\u05d0\u05d1"},

		{"empty", "", ""},
		{"not UTF-8", "a\xff", ""},
		{"NUL", "a\x00b", ""},
		{"tab", "a\tb", ""},
		{"compatibility form", "\ufb01sh", ""},
		{"no-break space", "a\u00a0b", ""},
		{"soft hyphen", "a\u00adb", ""},
		{"zero width joiner", "a\u200db", ""},
		{"variation selector", "\u2764\ufe0f", ""},
		{"private use", "\ue000", ""},
		{"replacement character", "\ufffd", ""},
		{"both directions", "\u05d0a", ""},
		{"right to left, digit last", "\u05d01", ""},
		{"too long", strings.Repeat("a", 1025), ""},
	} {
		got, err := PreparePassword(c.in)
		if got != c.want || (err == nil) != (c.want != "") {
			t.Errorf("%s: %q, %v; want %q", c.what, got, err, c.want)
		}
		if err != nil && !errors.Is(err, ErrPassword) {
			t.Errorf("%s: %v is not ErrPassword", c.what, err)
		}
	}
}

func TestValidDomain(t *testing.T) {
	for in, ok := range map[string]bool{
		"home.test": true, "xn--e1afmkfd.test": true,
		"": false, "Home.test": false, "a b": false, "a'/><x": false, "дом.test": false,
	} {
		if (ValidDomain(in) == nil) != ok {
			t.Errorf("%q: want ok=%v", in, ok)
		}
	}
}
