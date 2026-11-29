package httpapi

import (
	"bytes"
	"image"
	"image/jpeg"
	"image/png"
	"testing"
)

func BenchmarkNormalizeAvatar(b *testing.B) {
	for _, tc := range []struct {
		name          string
		width, height int
	}{
		{"NativePNG", 512, 512},
		{"LandscapeJPEG", 2048, 1536},
	} {
		b.Run(tc.name, func(b *testing.B) {
			src := image.NewNRGBA(image.Rect(0, 0, tc.width, tc.height))
			for y := range tc.height {
				for x := range tc.width {
					i := src.PixOffset(x, y)
					src.Pix[i], src.Pix[i+1], src.Pix[i+2], src.Pix[i+3] = byte(x/4), byte(y/4), byte((x+y)/8), 192
				}
			}
			var data bytes.Buffer
			var err error
			if tc.name == "NativePNG" {
				err = png.Encode(&data, src)
			} else {
				err = jpeg.Encode(&data, src, nil)
			}
			if err != nil {
				b.Fatal(err)
			}
			b.ReportAllocs()
			for b.Loop() {
				if _, err := normalizeAvatar(b.Context(), data.Bytes()); err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}
