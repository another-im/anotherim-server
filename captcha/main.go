// Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

// captcha-image writes a CAPTCHA to its standard output: a line with the
// text to be read, then the PNG that shows it. It takes nothing, so that the
// text stands in no argument and no environment; it chooses it by itself
// from the kernel's random numbers.
//
// The characters are drawn here, as strokes (glyphs, below): no font. Of
// those that are taken for one another none or one is used: 0 O D Q, 1 I L,
// 2 Z, 4 A, 5 S, 6 G, 8 B, U V. Each is turned, sheared, sized and moved by
// chance, its points too, the whole is bent by two waves, and two lines
// thinner than the strokes run through it.
package main

import (
	"bufio"
	"compress/zlib"
	"crypto/rand"
	"encoding/binary"
	"hash/crc32"
	"math"
	"os"
)

const (
	width, height = 300, 90
	length        = 6
)

type point struct{ x, y float64 }

// Each character: strokes of points in a box of 10 wide and 14 high.
var glyphs = map[byte][][]point{
	'A': {{{0, 14}, {5, 0}, {10, 14}}, {{2, 9}, {8, 9}}},
	'C': {{{10, 2.5}, {8, 0.6}, {5.5, 0}, {3, 0.7}, {1, 2.8}, {0, 6}, {0.3, 9.5}, {1.8, 12.4}, {4, 13.8}, {6.5, 13.9}, {8.6, 13}, {10, 11.4}}},
	'E': {{{10, 0}, {0, 0}, {0, 14}, {10, 14}}, {{0, 7}, {8, 7}}},
	'F': {{{10, 0}, {0, 0}, {0, 14}}, {{0, 7}, {8, 7}}},
	'H': {{{0, 0}, {0, 14}}, {{10, 0}, {10, 14}}, {{0, 7}, {10, 7}}},
	'J': {{{3, 0}, {10, 0}}, {{8, 0}, {8, 9}, {7.4, 11.8}, {5.8, 13.6}, {3.6, 14}, {1.4, 13}, {0, 11}}},
	'K': {{{0, 0}, {0, 14}}, {{10, 0}, {0, 8}}, {{3, 6}, {10, 14}}},
	'M': {{{0, 14}, {0, 0}, {5, 8}, {10, 0}, {10, 14}}},
	'N': {{{0, 14}, {0, 0}, {10, 14}, {10, 0}}},
	'P': {{{0, 14}, {0, 0}, {6, 0}, {8.6, 0.8}, {10, 2.8}, {10, 5.2}, {8.6, 7.2}, {6, 8}, {0, 8}}},
	'R': {{{0, 14}, {0, 0}, {6, 0}, {8.6, 0.7}, {10, 2.5}, {10, 4.6}, {8.6, 6.4}, {6, 7}, {0, 7}}, {{4.5, 7}, {10, 14}}},
	'T': {{{0, 0}, {10, 0}}, {{5, 0}, {5, 14}}},
	'W': {{{0, 0}, {2, 14}, {5, 5}, {8, 14}, {10, 0}}},
	'X': {{{0, 0}, {10, 14}}, {{10, 0}, {0, 14}}},
	'Y': {{{0, 0}, {5, 7}, {10, 0}}, {{5, 7}, {5, 14}}},
	'3': {{{0, 1.6}, {2.4, 0.2}, {5.4, 0}, {8, 1}, {9, 3.2}, {8, 5.6}, {5, 6.7}, {3, 6.7}}, {{5, 6.7}, {8.4, 7.8}, {10, 10}, {9.2, 12.4}, {6.6, 13.9}, {3.2, 14}, {0, 12.4}}},
	'7': {{{0, 0}, {10, 0}, {4, 14}}},
	'9': {{{9.4, 5}, {7.8, 7.4}, {5, 8.4}, {2.2, 7.6}, {0.4, 5.4}, {0.3, 2.9}, {2, 0.8}, {4.8, 0}, {7.6, 0.8}, {9.4, 2.8}, {10, 6}, {9.2, 10}, {7.2, 12.8}, {4, 14}}},
}

const alphabet = "ACEFHJKMNPRTWXY379"

var random = bufio.NewReaderSize(rand.Reader, 4096)

func bits() uint64 {
	var b [8]byte
	if _, err := random.Read(b[:1]); err != nil {
		os.Exit(1)
	}
	for i := 1; i < 8; i++ {
		c, err := random.ReadByte()
		if err != nil {
			os.Exit(1)
		}
		b[i] = c
	}
	return binary.LittleEndian.Uint64(b[:])
}

// between returns a number from a to b.
func between(a, b float64) float64 { return a + (b-a)*float64(bits()>>11)/(1<<53) }

var ink [height][width]float64

// dot blackens a round spot; its rim is soft.
func dot(p point, r float64) {
	for y := int(p.y - r - 1); y <= int(p.y+r+1); y++ {
		for x := int(p.x - r - 1); x <= int(p.x+r+1); x++ {
			if x < 0 || y < 0 || x >= width || y >= height {
				continue
			}
			v := r + 0.5 - math.Hypot(float64(x)-p.x, float64(y)-p.y)
			ink[y][x] = math.Max(ink[y][x], math.Min(1, v))
		}
	}
}

func main() {
	out := bufio.NewWriter(os.Stdout)
	draw(out)
	if out.Flush() != nil {
		os.Exit(1)
	}
}

// draw writes the text and its picture.
func draw(out *bufio.Writer) {
	ink = [height][width]float64{}
	text := make([]byte, length)
	for i := range text {
		text[i] = alphabet[bits()%uint64(len(alphabet))] // (2^64 is so much more that no character is favoured)
	}
	// the two waves
	ax, lx, px := between(1, 2.5), between(50, 90), between(0, 7)
	ay, ly, py := between(3, 6), between(110, 200), between(0, 7)
	bend := func(p point) point {
		return point{p.x + ax*math.Sin(p.y/lx*6.28+px), p.y + ay*math.Sin(p.x/ly*6.28+py)}
	}
	line := func(a, b point, r float64) {
		n := math.Ceil(math.Hypot(b.x-a.x, b.y-a.y) * 2)
		for i := 0.0; i <= n; i++ {
			t := i / n
			dot(bend(point{a.x + (b.x-a.x)*t, a.y + (b.y-a.y)*t}), r)
		}
	}
	x := between(12, 20)
	for _, c := range text {
		size, turn, shear := between(2.7, 3.3), between(-0.25, 0.25), between(-0.2, 0.2)
		wide, r, up := size*between(0.85, 1.05), between(1.9, 2.5), between(-7, 7)
		sin, cos := math.Sincos(turn)
		for _, stroke := range glyphs[c] {
			var last point
			for i, q := range stroke {
				u, v := (q.x-5+between(-0.3, 0.3))*wide, (q.y-7+between(-0.3, 0.3))*size
				u += shear * v
				p := point{x + 5*wide + u*cos - v*sin, height/2 + up + u*sin + v*cos}
				if i > 0 {
					line(last, p, r)
				}
				last = p
			}
		}
		x += 10*wide + between(9, 16)
	}
	for i := 0; i < 2; i++ { // the arcs
		a, b, c := point{between(0, 40), between(15, 75)}, point{between(90, 170), between(-10, 100)}, point{between(260, 299), between(15, 75)}
		last := a
		for t := 0.02; t < 1.01; t += 0.02 {
			p := point{(1-t)*(1-t)*a.x + 2*t*(1-t)*b.x + t*t*c.x, (1-t)*(1-t)*a.y + 2*t*(1-t)*b.y + t*t*c.y}
			line(last, p, between(0.8, 1.1))
			last = p
		}
	}
	out.Write(append(text, '\n'))
	writePNG(out)
}

// writePNG writes the ink as a PNG of 16 greys, with no word in it but the picture.
func writePNG(out *bufio.Writer) {
	chunk := func(name string, data []byte) {
		var n [4]byte
		binary.BigEndian.PutUint32(n[:], uint32(len(data)))
		out.Write(n[:])
		data = append([]byte(name), data...)
		out.Write(data)
		binary.BigEndian.PutUint32(n[:], crc32.ChecksumIEEE(data))
		out.Write(n[:])
	}
	out.WriteString("\x89PNG\r\n\x1a\n")
	chunk("IHDR", []byte{0, 0, width >> 8, width & 255, 0, 0, height >> 8, height & 255, 4, 0, 0, 0, 0})
	var data buffer
	z := zlib.NewWriter(&data)
	for y := range ink {
		row := make([]byte, 1+width/2)
		for x, v := range ink[y] {
			g := byte(15 - math.Round(13*math.Max(0, math.Min(1, v))))
			row[1+x/2] |= g << (4 * (1 - x%2))
		}
		z.Write(row)
	}
	z.Close()
	chunk("IDAT", data)
	chunk("IEND", nil)
}

type buffer []byte

func (b *buffer) Write(p []byte) (int, error) { *b = append(*b, p...); return len(p), nil }
