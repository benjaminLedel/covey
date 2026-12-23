package foldersync

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"testing"
	"time"
)

// copyOf is an agent's copy in memory.
type copyOf struct {
	files   map[string]string
	times   map[string]int
	clock   int
	gone    bool
	mark    int64
	fetched int
}

func (c *copyOf) set(rel, text string) { c.clock++; c.files[rel] = text; c.times[rel] = c.clock }
func (c *copyOf) at(rel string) RemoteFile {
	return RemoteFile{Rel: rel, Size: int64(len(c.files[rel])), ModTime: fmt.Sprint(c.times[rel])}
}
func (c *copyOf) Tree(context.Context) ([]RemoteFile, bool, error) {
	var out []RemoteFile
	for rel := range c.files {
		out = append(out, c.at(rel))
	}
	return out, !c.gone, nil
}
func (c *copyOf) Upload(_ context.Context, files []Upload) ([]RemoteFile, error) {
	c.gone = false
	var out []RemoteFile
	for _, f := range files {
		c.set(f.Rel, string(f.Data))
		out = append(out, c.at(f.Rel))
	}
	return out, nil
}
func (c *copyOf) Download(_ context.Context, rel string, w io.Writer) error {
	c.fetched++
	_, err := io.WriteString(w, c.files[rel])
	return err
}
func (c *copyOf) Delete(_ context.Context, rel string) error { delete(c.files, rel); return nil }
func (c *copyOf) Move(_ context.Context, from, to string) error {
	c.set(to, c.files[from])
	delete(c.files, from)
	return nil
}
func (c *copyOf) Mark(_ context.Context, n int64) error { c.mark = n; return nil }
func (c *copyOf) Marked(context.Context) (int64, error) { return c.mark, nil }

type pair struct {
	t     *testing.T
	dir   string
	f     *Folder
	c     *copyOf
	trash []string
	tick  time.Time
}

func newPair(t *testing.T) *pair {
	p := &pair{t: t, dir: filepath.Join(t.TempDir(), "Angebote"), tick: time.Now().Add(-time.Hour)}
	if err := os.Mkdir(p.dir, 0o755); err != nil {
		t.Fatal(err)
	}
	p.c = &copyOf{files: map[string]string{}, times: map[string]int{}}
	p.f = &Folder{Path: p.dir, AgentName: "Ada", StatePath: filepath.Join(t.TempDir(), "s", "a.json"), Remote: p.c,
		Trash: func(file string) error { p.trash = append(p.trash, filepath.Base(file)); return os.Remove(file) }}
	return p
}

func (p *pair) put(rel, text string) {
	p.t.Helper()
	file := filepath.Join(p.dir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
		p.t.Fatal(err)
	}
	if err := os.WriteFile(file, []byte(text), 0o644); err != nil {
		p.t.Fatal(err)
	}
	p.tick = p.tick.Add(time.Second)
	if err := os.Chtimes(file, p.tick, p.tick); err != nil {
		p.t.Fatal(err)
	}
}

func (p *pair) round() Result {
	p.t.Helper()
	res, err := p.f.Round(context.Background())
	if err != nil {
		p.t.Fatal(err)
	}
	return res
}

func (p *pair) local() map[string]string {
	out := map[string]string{}
	_ = filepath.WalkDir(p.dir, func(file string, d fs.DirEntry, _ error) error {
		if d.Type().IsRegular() {
			raw, _ := os.ReadFile(file)
			rel, _ := filepath.Rel(p.dir, file)
			out[filepath.ToSlash(rel)] = string(raw)
		}
		return nil
	})
	return out
}

func (p *pair) want(local, remote map[string]string) {
	p.t.Helper()
	if got := p.local(); !reflect.DeepEqual(got, local) {
		p.t.Errorf("folder: %v, want %v", got, local)
	}
	if !reflect.DeepEqual(p.c.files, remote) {
		p.t.Errorf("copy: %v, want %v", p.c.files, remote)
	}
}

type m = map[string]string

func TestBothDirections(t *testing.T) {
	p := newPair(t)
	p.put("a.txt", "one")
	p.put("sub/b.txt", "two")
	p.put(".git/config", "x")
	p.put("node_modules/y/z.js", "x")
	p.round()
	p.want(m{"a.txt": "one", "sub/b.txt": "two", ".git/config": "x", "node_modules/y/z.js": "x"}, m{"a.txt": "one", "sub/b.txt": "two"})
	os.RemoveAll(filepath.Join(p.dir, ".git"))
	os.RemoveAll(filepath.Join(p.dir, "node_modules"))
	if res := p.round(); res.Changed != 0 || p.c.fetched != 0 {
		t.Errorf("a round without a change did something: %+v, %d downloads", res, p.c.fetched)
	}

	p.put("a.txt", "one, changed")
	p.c.set("sub/b.txt", "two, by the agent")
	p.c.set("new/c.txt", "three")
	p.round()
	same := m{"a.txt": "one, changed", "sub/b.txt": "two, by the agent", "new/c.txt": "three"}
	p.want(same, same)
}

// A round that carries one file among many says so (#934); one that carries
// nothing says nothing.
func TestProgressIsToldFromTheFirstFile(t *testing.T) {
	p := newPair(t)
	for _, n := range []string{"a", "b", "c", "d"} {
		p.put(n, n)
	}
	p.round()
	var told [][2]int
	p.f.Progress = func(done, total int) { told = append(told, [2]int{done, total}) }
	p.round()
	if len(told) != 0 {
		t.Fatalf("nothing changed: %v", told)
	}
	p.put("c", "changed")
	p.round()
	if len(told) == 0 || told[0] != [2]int{3, 4} {
		t.Fatalf("one file of four: %v", told)
	}
}

func TestDeletionsGoToTheTrash(t *testing.T) {
	p := newPair(t)
	for _, n := range []string{"a", "b", "c"} {
		p.put(n, n)
	}
	p.round()
	os.Remove(filepath.Join(p.dir, "a"))
	delete(p.c.files, "b")
	p.round()
	p.want(m{"c": "c"}, m{"c": "c"})
	if !reflect.DeepEqual(p.trash, []string{"b"}) {
		t.Errorf("trash: %v", p.trash)
	}
}

func TestChangedAgainstDeletedKeepsTheChange(t *testing.T) {
	p := newPair(t)
	p.put("a", "a")
	p.put("b", "b")
	p.put("c", "c")
	p.round()
	p.put("a", "a2")
	delete(p.c.files, "a")
	os.Remove(filepath.Join(p.dir, "b"))
	p.c.set("b", "b2")
	p.round()
	same := m{"a": "a2", "b": "b2", "c": "c"}
	p.want(same, same)
}

func TestChangedOnBothSidesIsKeptTwice(t *testing.T) {
	p := newPair(t)
	p.put("plan.txt", "0")
	p.round()
	p.put("plan.txt", "mine")
	p.c.set("plan.txt", "theirs")
	if res := p.round(); !reflect.DeepEqual(res.Conflicts, []string{"plan (Ada).txt"}) {
		t.Errorf("conflicts: %v", res.Conflicts)
	}
	past := time.Now().Add(-time.Minute)
	_ = os.Chtimes(filepath.Join(p.dir, "plan (Ada).txt"), past, past)
	p.round()
	same := m{"plan.txt": "mine", "plan (Ada).txt": "theirs"}
	p.want(same, same)
}

func TestReadOnlyBringsNothingBack(t *testing.T) {
	p := newPair(t)
	p.f.ReadOnly = true
	p.put("a", "a")
	p.put("b", "b")
	p.round()
	p.c.set("a", "by the agent")
	p.c.set("own", "the agent's")
	delete(p.c.files, "b")
	p.round()
	p.want(m{"a": "a", "b": "b"}, m{"a": "by the agent", "own": "the agent's", "b": "b"})
	p.put("a", "a2")
	p.round()
	p.want(m{"a": "a2", "b": "b"}, m{"a": "a2", "a (Ada)": "by the agent", "own": "the agent's", "b": "b"})
}

func TestAnEmptiedOrMissingFolderStops(t *testing.T) {
	p := newPair(t)
	p.put("a", "a")
	p.round()
	os.Remove(filepath.Join(p.dir, "a"))
	if _, err := p.f.Round(context.Background()); !errors.Is(err, ErrEmptied) {
		t.Errorf("emptied: %v", err)
	}
	os.Remove(p.dir)
	if _, err := p.f.Round(context.Background()); !errors.Is(err, ErrMissing) {
		t.Errorf("missing: %v", err)
	}
	if len(p.c.files) != 1 {
		t.Errorf("the copy was emptied: %v", p.c.files)
	}
}

func TestMostOfTheCopyDeletedIsPutBack(t *testing.T) {
	p := newPair(t)
	all := m{}
	for i := range 10 {
		n := fmt.Sprintf("f%d", i)
		p.put(n, n)
		all[n] = n
	}
	p.round()
	p.c.files = map[string]string{}
	p.round()
	p.want(all, all)
	if len(p.trash) != 0 {
		t.Errorf("trash: %v", p.trash)
	}
}

func TestACopySetBackIsNotADeletion(t *testing.T) {
	p := newPair(t)
	p.put("a", "a")
	p.round()
	old := p.c.mark
	p.put("b", "b")
	p.round()
	// The host is lost, the home comes back from before the second round.
	delete(p.c.files, "b")
	p.c.mark = old
	p.round()
	p.want(m{"a": "a", "b": "b"}, m{"a": "a", "b": "b"})
	// And a home that is new altogether.
	p.c.files, p.c.gone, p.c.mark = map[string]string{}, true, 0
	p.round()
	p.want(m{"a": "a", "b": "b"}, m{"a": "a", "b": "b"})
}

func TestNamesFromTheCopyStayInside(t *testing.T) {
	p := newPair(t)
	outside := t.TempDir()
	if err := os.Symlink(outside, filepath.Join(p.dir, "link")); err != nil {
		t.Skip(err)
	}
	p.put("A.txt", "mine")
	for _, n := range []string{"../out", "/abs", "a/../../b", "x\\y", "c:d", "line\nbreak", ".git/hooks/pre-commit"} {
		p.c.set(n, "x")
	}
	p.c.set("a.TXT", "case only")
	res, err := p.f.Round(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	sort.Strings(res.Skipped)
	if len(res.Skipped) != 8 {
		t.Errorf("skipped: %q", res.Skipped)
	}
	if got := p.local(); !reflect.DeepEqual(got, m{"A.txt": "mine"}) {
		t.Errorf("folder: %v", got)
	}
	p.c.files = map[string]string{"link/evil": "x", "A.txt": "mine"}
	p.round()
	if entries, _ := os.ReadDir(outside); len(entries) != 0 {
		t.Error("a link was followed out of the folder")
	}
}

func TestAFileBeingWrittenWaits(t *testing.T) {
	p := newPair(t)
	p.put("a", "a")
	p.round()
	if err := os.WriteFile(filepath.Join(p.dir, "b"), []byte("half"), 0o644); err != nil {
		t.Fatal(err)
	}
	p.round()
	if _, ok := p.c.files["b"]; ok {
		t.Error("taken while it was being written")
	}
}

func TestWithdrawLeavesWhatTheAgentMade(t *testing.T) {
	p := newPair(t)
	p.put("a", "a")
	p.put("b", "b")
	p.round()
	p.c.set("b", "changed")
	p.c.set("own", "own")
	if err := p.f.Withdraw(context.Background()); err != nil {
		t.Fatal(err)
	}
	p.want(m{"a": "a", "b": "b"}, m{"b": "changed", "own": "own"})
}
