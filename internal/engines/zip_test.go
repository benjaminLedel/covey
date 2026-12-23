package engines

import (
	"archive/zip"
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func zipped(t *testing.T, name string, mode os.FileMode) []byte {
	t.Helper()
	var buf bytes.Buffer
	w := zip.NewWriter(&buf)
	h := &zip.FileHeader{Name: name}
	h.SetMode(mode)
	f, err := w.CreateHeader(h)
	if err != nil {
		t.Fatal(err)
	}
	_, _ = f.Write([]byte("x"))
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestUnpackZip(t *testing.T) {
	dst := t.TempDir()
	if err := unpackZip(zipped(t, "a/b/tool", 0o755), dst); err != nil {
		t.Fatal(err)
	}
	st, err := os.Stat(filepath.Join(dst, "a", "b", "tool"))
	if err != nil || st.Mode().Perm()&0o100 == 0 {
		t.Fatalf("the program cannot be run: %v %v", st, err)
	}
	for name, mode := range map[string]os.FileMode{"../out": 0o644, "/abs": 0o644, "a/../../out": 0o644, "link": os.ModeSymlink | 0o777} {
		if err := unpackZip(zipped(t, name, mode), t.TempDir()); err == nil {
			t.Errorf("%s was unpacked", name)
		}
	}
	if err := unpackZip([]byte("not a zip"), t.TempDir()); err == nil {
		t.Error("garbage was unpacked")
	}
}
