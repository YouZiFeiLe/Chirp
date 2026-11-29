package httpapi

import (
	"bytes"
	"context"
	"errors"
	"image"
	_ "image/jpeg"
	"image/png"
	"time"

	"golang.org/x/image/draw"
)

const avatarSize = 512
const maxAvatarPixels = 4 * 1024 * 1024
const maxAvatarDimension = 8192

var errInvalidAvatar = errors.New("invalid avatar image")
var errAvatarDimensions = errors.New("avatar dimensions exceed limits")
var errAvatarBusy = errors.New("avatar processor unavailable")

func (s *Server) processAvatar(ctx context.Context, data []byte) ([]byte, error) {
	select {
	case s.avatarProcessing <- struct{}{}:
		defer func() { <-s.avatarProcessing }()
	default:
		return nil, errAvatarBusy
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	return normalizeAvatar(ctx, data)
}

// Image codecs read compressed input synchronously. Check the deadline at reads
// and between stages so canceled work never outlives its processing slot.
type avatarReader struct {
	ctx context.Context
	src *bytes.Reader
}

func (r avatarReader) Read(p []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err
	}
	return r.src.Read(p)
}

// Re-encode only decoded pixels, including for already square native uploads.
func normalizeAvatar(ctx context.Context, data []byte) ([]byte, error) {
	input := avatarReader{ctx: ctx, src: bytes.NewReader(data)}
	cfg, format, err := image.DecodeConfig(input)
	if deadlineErr := ctx.Err(); deadlineErr != nil {
		return nil, deadlineErr
	}
	if err != nil || (format != "jpeg" && format != "png") {
		return nil, errInvalidAvatar
	}
	if cfg.Width < 1 || cfg.Height < 1 || cfg.Width > maxAvatarDimension || cfg.Height > maxAvatarDimension || int64(cfg.Width)*int64(cfg.Height) > maxAvatarPixels {
		return nil, errAvatarDimensions
	}

	input.src.Reset(data)
	src, decodedFormat, err := image.Decode(input)
	if deadlineErr := ctx.Err(); deadlineErr != nil {
		return nil, deadlineErr
	}
	if err != nil || decodedFormat != format || src.Bounds().Dx() != cfg.Width || src.Bounds().Dy() != cfg.Height {
		return nil, errInvalidAvatar
	}
	bounds := src.Bounds()
	side := min(bounds.Dx(), bounds.Dy())
	topLeft := bounds.Min.Add(image.Pt((bounds.Dx()-side)/2, (bounds.Dy()-side)/2))
	crop := image.Rect(0, 0, side, side).Add(topLeft)
	dst := image.NewRGBA(image.Rect(0, 0, avatarSize, avatarSize))
	draw.ApproxBiLinear.Scale(dst, dst.Bounds(), src, crop, draw.Src, nil)
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	var output bytes.Buffer
	if err := png.Encode(&output, dst); err != nil {
		return nil, err
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	return output.Bytes(), nil
}
