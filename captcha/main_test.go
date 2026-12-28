// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

package main

import (
	"bufio"
	"bytes"
	"image/png"
	"strings"
	"testing"
)

func one(t *testing.T) (string, []byte) {
	t.Helper()
	var out bytes.Buffer
	w := bufio.NewWriter(&out)
	draw(w)
	w.Flush()
	text, picture, found := strings.Cut(out.String(), "\n")
	if !found || len(text) != length {
		t.Fatalf("no text in front of the picture: %q", text)
	}
	return text, []byte(picture)
}

func TestPicture(t *testing.T) {
	// 18^6 texts are possible, so of 300 two are the same about once in 760 runs, by chance; twice in one run, never
	seen, again := map[string]bool{}, 0
	for range 300 {
		text, picture := one(t)
		for _, c := range text {
			if !strings.ContainsRune(alphabet, c) {
				t.Fatalf("%q has %q", text, c)
			}
		}
		if seen[text] {
			if again++; again > 1 {
				t.Fatalf("%q, the second text that came twice", text)
			}
		}
		seen[text] = true
		if len(picture) > 8<<10 {
			t.Errorf("%d bytes: clients take 8 KiB in a stanza (XEP-0231)", len(picture))
		}
		if bytes.Contains(picture, []byte(text)) {
			t.Errorf("%q stands in the picture's bytes", text)
		}
		if n := bytes.Count(picture, []byte("tEXt")) + bytes.Count(picture, []byte("tIME")); n != 0 {
			t.Error("the picture has more in it than the picture")
		}
		img, err := png.Decode(bytes.NewReader(picture))
		if err != nil {
			t.Fatal(err)
		}
		if b := img.Bounds(); b.Dx() != width || b.Dy() != height {
			t.Fatalf("%v", b)
		}
		// opaque, dark on light: a dark theme shows it as a light one does
		dark, all := 0, 0
		for y := range height {
			for x := range width {
				r, _, _, a := img.At(x, y).RGBA()
				if a != 0xffff {
					t.Fatal("transparent")
				}
				if all++; r < 0x8000 {
					dark++
				}
			}
		}
		if share := float64(dark) / float64(all); share < 0.04 || share > 0.30 {
			t.Errorf("%q: %.2f of it is dark", text, share)
		}
	}
}

func TestEachCharacterIsDrawnInside(t *testing.T) {
	for _, c := range alphabet {
		strokes, known := glyphs[byte(c)]
		if !known {
			t.Errorf("%q has no strokes", c)
		}
		for _, s := range strokes {
			for _, p := range s {
				if p.x < 0 || p.x > 10 || p.y < 0 || p.y > 14 {
					t.Errorf("%q leaves its box at %v", c, p)
				}
			}
		}
	}
	if len(glyphs) != len(alphabet) {
		t.Errorf("%d characters drawn, %d in use", len(glyphs), len(alphabet))
	}
}

// Nothing of the last picture is in the next, and every character comes up.
func TestChance(t *testing.T) {
	count := map[rune]int{}
	for range 600 {
		text, _ := one(t)
		for _, c := range text {
			count[c]++
		}
	}
	for _, c := range alphabet {
		if n := count[c]; n < 130 || n > 280 { // 200 expected
			t.Errorf("%q came %d times of 3600", c, n)
		}
	}
}
