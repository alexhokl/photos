package cmd

import (
	"bytes"
	"image"
	"image/color"
	"image/color/palette"
	"math/rand/v2"
	"testing"
)

// legacyRGBAPixels is the per-pixel conversion imageToRGBAPixels replaced:
// the high byte of each 16-bit channel returned by color.Color.RGBA.
func legacyRGBAPixels(img image.Image) []byte {
	bounds := img.Bounds()
	out := make([]byte, 0, bounds.Dx()*bounds.Dy()*4)
	for y := bounds.Min.Y; y < bounds.Max.Y; y++ {
		for x := bounds.Min.X; x < bounds.Max.X; x++ {
			r, g, b, a := img.At(x, y).RGBA()
			out = append(out, byte(r>>8), byte(g>>8), byte(b>>8), byte(a>>8))
		}
	}
	return out
}

func fillRandom(pix []byte, rng *rand.Rand) {
	for i := range pix {
		pix[i] = byte(rng.UintN(256))
	}
}

func TestImageToRGBAPixels(t *testing.T) {
	rng := rand.New(rand.NewPCG(1, 2))
	// A non-zero origin checks that bounds.Min is honoured.
	rect := image.Rect(3, 5, 3+17, 5+11)

	partialAlpha := image.NewNRGBA(image.Rect(0, 0, 2, 2))
	partialAlpha.SetNRGBA(0, 0, color.NRGBA{R: 255, G: 0, B: 0, A: 255})
	partialAlpha.SetNRGBA(1, 0, color.NRGBA{R: 255, G: 128, B: 0, A: 128})
	partialAlpha.SetNRGBA(0, 1, color.NRGBA{R: 10, G: 200, B: 90, A: 1})
	partialAlpha.SetNRGBA(1, 1, color.NRGBA{R: 255, G: 255, B: 255, A: 0})

	nrgba := image.NewNRGBA(rect)
	fillRandom(nrgba.Pix, rng)
	rgba := image.NewRGBA(rect)
	for y := rect.Min.Y; y < rect.Max.Y; y++ {
		for x := rect.Min.X; x < rect.Max.X; x++ {
			rgba.Set(x, y, nrgba.At(x, y))
		}
	}
	nrgba64 := image.NewNRGBA64(rect)
	fillRandom(nrgba64.Pix, rng)
	rgba64 := image.NewRGBA64(rect)
	for y := rect.Min.Y; y < rect.Max.Y; y++ {
		for x := rect.Min.X; x < rect.Max.X; x++ {
			rgba64.Set(x, y, nrgba64.At(x, y))
		}
	}
	gray := image.NewGray(rect)
	fillRandom(gray.Pix, rng)
	gray16 := image.NewGray16(rect)
	fillRandom(gray16.Pix, rng)
	cmyk := image.NewCMYK(rect)
	fillRandom(cmyk.Pix, rng)
	paletted := image.NewPaletted(rect, palette.Plan9)
	fillRandom(paletted.Pix, rng)
	alpha := image.NewAlpha(rect)
	fillRandom(alpha.Pix, rng)

	tests := map[string]image.Image{
		"nrgba partial alpha": partialAlpha,
		"nrgba":               nrgba,
		"rgba":                rgba,
		"nrgba64":             nrgba64,
		"rgba64":              rgba64,
		"gray":                gray,
		"gray16":              gray16,
		"cmyk":                cmyk,
		"paletted":            paletted,
		"alpha":               alpha,
	}
	for _, ratio := range []image.YCbCrSubsampleRatio{
		image.YCbCrSubsampleRatio444,
		image.YCbCrSubsampleRatio422,
		image.YCbCrSubsampleRatio420,
		image.YCbCrSubsampleRatio440,
		image.YCbCrSubsampleRatio411,
		image.YCbCrSubsampleRatio410,
	} {
		ycbcr := image.NewYCbCr(rect, ratio)
		fillRandom(ycbcr.Y, rng)
		fillRandom(ycbcr.Cb, rng)
		fillRandom(ycbcr.Cr, rng)
		tests["ycbcr "+ratio.String()] = ycbcr
		nycbcra := image.NewNYCbCrA(rect, ratio)
		fillRandom(nycbcra.Y, rng)
		fillRandom(nycbcra.Cb, rng)
		fillRandom(nycbcra.Cr, rng)
		fillRandom(nycbcra.A, rng)
		tests["nycbcra "+ratio.String()] = nycbcra
	}

	for name, img := range tests {
		t.Run(name, func(t *testing.T) {
			want := legacyRGBAPixels(img)
			got := imageToRGBAPixels(img)
			if !bytes.Equal(got, want) {
				t.Errorf("imageToRGBAPixels() differs from per-pixel conversion\ngot  %v\nwant %v", got, want)
			}
		})
	}
}

func TestImageToRGBAPixelsPartialAlphaIsPremultiplied(t *testing.T) {
	img := image.NewNRGBA(image.Rect(0, 0, 1, 1))
	img.SetNRGBA(0, 0, color.NRGBA{R: 255, G: 128, B: 0, A: 128})
	got := imageToRGBAPixels(img)
	want := []byte{128, 64, 0, 128}
	if !bytes.Equal(got, want) {
		t.Errorf("imageToRGBAPixels() = %v, want %v", got, want)
	}
}
