package authorization

import (
	"encoding/base64"
	"os"
	"path/filepath"
	"runtime"
	"testing"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testfs"
)

func TestSeedFileIsOwnerOnlyAndRegular(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "key")
	data := []byte(base64.StdEncoding.EncodeToString(make([]byte, 32)))
	if err := os.WriteFile(path, data, 0600); err != nil {
		t.Fatal(err)
	}
	for _, mode := range []os.FileMode{0400, 0600, 0644, 0640, 0444, 0700} {
		if err := os.Chmod(path, mode); err != nil {
			t.Fatal(err)
		}
		_, err := ReadKeyFile(path)
		ownerOnly := runtime.GOOS != "windows" && (mode == 0400 || mode == 0600)
		if (err == nil) != ownerOnly {
			t.Errorf("mode %o: %v", mode, err)
		}
	}
	if err := os.Chmod(path, 0600); err != nil {
		t.Fatal(err)
	}
	t.Run("symlink", func(t *testing.T) {
		link := path + ".link"
		testfs.Symlink(t, path, link)
		if _, err := ReadKeyFile(link); err == nil {
			t.Fatal("symlink accepted")
		}
	})
	if err := os.WriteFile(path, append(data, '\n'), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := ReadKeyFile(path); err == nil {
		t.Fatal("noncanonical seed accepted")
	}
}
