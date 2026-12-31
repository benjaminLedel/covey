package skills

import (
	"bytes"
	"io/fs"
	"os"
	"path/filepath"
	"testing"
)

// .claude/skills holds the copy Claude Code reads inside this repository.
// Edited there, a change never reaches the shipped skill, and the next
// `make build` takes it back (#1055).
func TestTheCopyInTheRepositoryIsTheShippedSkill(t *testing.T) {
	err := fs.WalkDir(FS, ".", func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		shipped, err := FS.ReadFile(path)
		if err != nil {
			return err
		}
		copied, err := os.ReadFile(filepath.Join("..", ".claude", "skills", path))
		if err != nil {
			t.Errorf("no copy of %s — run `make skill-sync`: %v", path, err)
			return nil
		}
		if !bytes.Equal(shipped, copied) {
			t.Errorf("%s differs from its copy under .claude/skills — edit skills/ and run `make skill-sync`", path)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}
