// Package foldersync keeps a folder of somebody's computer in step with the
// copy an agent works on (#885).
//
// It compares three states: the folder, the copy, and what both were when they
// last agreed. That third one is what tells "new here" from "deleted there".
//
// Four rules outrank being in step, because the folder is somebody's work:
//   - A file changed on both sides is kept twice, never overwritten.
//   - A file the agent deleted goes to the trash, not away.
//   - A folder that is suddenly empty or gone (an unplugged drive) stops the
//     work instead of emptying the copy, and an agent that deleted most of the
//     copy does not empty the folder.
//   - The copy is written by an agent, so its names are input: nothing leads
//     out of the folder, and no link is followed.
package foldersync

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// RemoteFile is one file of the copy, its path relative to the folder.
type RemoteFile struct {
	Rel     string
	Size    int64
	ModTime string
}

// Remote is the agent's copy.
type Remote interface {
	// Tree lists every file. exists is false when there is no copy (yet).
	Tree(ctx context.Context) (files []RemoteFile, exists bool, err error)
	// Upload answers with what the copy says about each file afterwards.
	Upload(ctx context.Context, files []Upload) ([]RemoteFile, error)
	Download(ctx context.Context, rel string, w io.Writer) error
	Delete(ctx context.Context, rel string) error
	Move(ctx context.Context, from, to string) error
	// Mark and Marked keep a number with the copy that grows with every change
	// made to it from here. A copy that carries a smaller one than the last
	// written is an older state, restored after a host was lost.
	Mark(ctx context.Context, n int64) error
	Marked(ctx context.Context) (int64, error)
}

// Upload is a file on its way to the copy.
type Upload struct {
	Rel  string
	Data []byte
}

// Limits. A folder beyond them is one to leave on the computer.
const (
	MaxFiles    = 20000
	MaxBytes    = 10 << 30
	MaxFileSize = 64 << 20 // sandboxfs.MaxWriteBytes, the server's own limit

	batchFiles = 50
	batchBytes = 16 << 20

	// settle is how long a file has to be left alone before it is taken: a
	// program may still be writing it.
	settle = 2 * time.Second
)

// Reasons a folder is not being followed.
var (
	ErrMissing  = errors.New("the folder is not there")
	ErrEmptied  = errors.New("the folder is empty, and was not before")
	ErrTooLarge = errors.New("the folder is too large to keep in step")
	// ErrWaiting comes from a Remote whose copy cannot be written right now.
	ErrWaiting = errors.New("the agent's files are not reachable right now")
)

// Folder is one folder kept in step.
type Folder struct {
	Path      string
	ReadOnly  bool // the agent's changes do not come back
	AgentName string
	StatePath string
	Remote    Remote
	// Trash takes a file the agent deleted. Its argument is the full path.
	Trash func(file string) error
	// Progress hears how far a round is.
	Progress func(done, total int)

	Now func() time.Time
}

// progressEvery is how often Progress is told.
const progressEvery = 250 * time.Millisecond

// Result is what a round found and did.
type Result struct {
	Files     int
	Bytes     int64
	Changed   int
	Skipped   []string // too large, or a name that cannot be held on the other side
	Conflicts []string // kept twice
	// Settling: files somebody was still writing; the next round's.
	Settling int
}

type agreed struct {
	Hash       string `json:"h"`
	LocalSize  int64  `json:"ls"`
	LocalTime  int64  `json:"lt"`
	RemoteSize int64  `json:"rs"`
	RemoteTime string `json:"rt"`
}

type localFile struct {
	size  int64
	mtime time.Time
}

func (l localFile) same(a agreed) bool {
	return l.size == a.LocalSize && l.mtime.UnixNano() == a.LocalTime
}

func sameRemote(r RemoteFile, a agreed) bool {
	return r.Size == a.RemoteSize && r.ModTime == a.RemoteTime
}

// skipped names are never part of a folder: they are a machine's leftovers, can
// be fetched again, or belong to a program that has the file open.
func skipped(name string) bool {
	switch name {
	case ".DS_Store", ".git", "node_modules", ".venv", "__pycache__", "Thumbs.db", "desktop.ini",
		".Trash", ".Spotlight-V100", ".fseventsd", ".TemporaryItems", ".localized":
		return true
	}
	return strings.HasPrefix(name, "~$") || strings.HasPrefix(name, ".covey-") || strings.HasPrefix(name, "._") ||
		strings.HasSuffix(name, ".icloud")
}

// usable tells whether a name from the other side can be held here.
func usable(rel string) bool {
	if !fs.ValidPath(rel) || rel == "." || !filepath.IsLocal(filepath.FromSlash(rel)) || strings.ContainsAny(rel, "\\:") {
		return false
	}
	for _, r := range rel {
		if r < 0x20 || r == 0x7f {
			return false
		}
	}
	for _, part := range strings.Split(rel, "/") {
		if skipped(part) {
			return false
		}
	}
	return true
}

// Round brings both sides together once.
func (f *Folder) Round(ctx context.Context) (Result, error) {
	var res Result
	info, err := os.Stat(f.Path)
	if err != nil || !info.IsDir() {
		return res, ErrMissing
	}
	root, err := os.OpenRoot(f.Path)
	if err != nil {
		return res, fmt.Errorf("the folder cannot be opened: %w", err)
	}
	defer root.Close()

	base, mark, err := f.load()
	if err != nil {
		return res, err
	}
	local, busy, err := f.scan(root, &res)
	if err != nil {
		return res, err
	}
	if len(local) == 0 && len(busy) == 0 && len(base) > 0 {
		return res, ErrEmptied
	}
	list, exists, err := f.Remote.Tree(ctx)
	if err != nil {
		return res, err
	}
	if exists && len(base) > 0 {
		at, err := f.Remote.Marked(ctx)
		if err != nil {
			return res, err
		}
		exists = at >= mark
	}
	if !exists {
		// Gone as a whole or set back to an older state: that is a new copy to
		// compare by content, not a hundred deletions by the agent.
		base = map[string]agreed{}
	}
	remote := make(map[string]RemoteFile, len(list))
	for _, r := range list {
		if usable(r.Rel) {
			remote[r.Rel] = r
		} else {
			res.Skipped = append(res.Skipped, r.Rel)
		}
	}
	gone := 0
	for rel := range base {
		if _, ok := remote[rel]; !ok {
			if _, here := local[rel]; here {
				gone++
			}
		}
	}
	// Most of the copy deleted is an accident more often than a wish. It is
	// put back; whoever wants the files gone deletes them in the folder.
	restore := gone > 5 && gone*2 > len(base)

	r := &round{f: f, ctx: ctx, root: root, base: base, local: local, remote: remote, res: &res,
		restore: restore, mark: mark, folded: map[string]string{}}
	for rel := range local {
		r.folded[strings.ToLower(rel)] = rel
	}
	rels := map[string]bool{}
	for rel := range local {
		rels[rel] = true
	}
	for rel := range remote {
		rels[rel] = true
	}
	for rel := range base {
		rels[rel] = true
	}
	order := make([]string, 0, len(rels))
	for rel := range rels {
		if !busy[rel] {
			order = append(order, rel)
		}
	}
	sort.Strings(order)
	var told time.Time
	for i, rel := range order {
		if err := ctx.Err(); err != nil {
			return res, errors.Join(err, f.save(base, r.mark))
		}
		if err := r.one(rel); err != nil {
			return res, errors.Join(err, r.flush(), f.save(base, r.mark))
		}
		// From the first file that is carried, and then a few times a second:
		// a round of one file is one somebody waits for, too (#934).
		if f.Progress != nil && res.Changed > 0 && time.Since(told) > progressEvery {
			told = time.Now()
			f.Progress(i+1, len(order))
		}
	}
	if err := r.flush(); err != nil {
		return res, errors.Join(err, f.save(base, r.mark))
	}
	res.Files = len(local)
	for _, l := range local {
		res.Bytes += l.size
	}
	return res, f.save(base, r.mark)
}

// Withdraw takes the copy back when a folder is no longer shared: every file
// that is still what the folder gave. What the agent made or changed stays
// its own.
func (f *Folder) Withdraw(ctx context.Context) error {
	base, _, err := f.load()
	if err != nil {
		return err
	}
	list, _, err := f.Remote.Tree(ctx)
	if err != nil {
		return err
	}
	for _, r := range list {
		if a, ok := base[r.Rel]; ok && sameRemote(r, a) {
			if err := f.Remote.Delete(ctx, r.Rel); err != nil {
				return err
			}
			delete(base, r.Rel)
		}
	}
	if err := os.Remove(f.StatePath); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return nil
}

func (f *Folder) now() time.Time {
	if f.Now != nil {
		return f.Now()
	}
	return time.Now()
}

func (f *Folder) scan(root *os.Root, res *Result) (map[string]localFile, map[string]bool, error) {
	out, busy := map[string]localFile{}, map[string]bool{}
	var total int64
	err := fs.WalkDir(root.FS(), ".", func(rel string, d fs.DirEntry, err error) error {
		if err != nil {
			// A file gone between the listing and the look at it is a change
			// for the next round. A directory that cannot be read is not: its
			// files would count as deleted.
			if errors.Is(err, fs.ErrNotExist) && rel != "." {
				return nil
			}
			return fmt.Errorf("%s cannot be read: %w", rel, err)
		}
		if rel == "." {
			return nil
		}
		if skipped(d.Name()) {
			if d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if !d.Type().IsRegular() {
			return nil // directories come with their files; links are not followed
		}
		info, err := d.Info()
		if err != nil {
			if errors.Is(err, fs.ErrNotExist) {
				return nil
			}
			return err
		}
		if info.Size() > MaxFileSize || !usable(rel) {
			res.Skipped = append(res.Skipped, rel)
			busy[rel] = true
			return nil
		}
		if f.now().Sub(info.ModTime()) < settle && f.now().After(info.ModTime()) {
			busy[rel] = true
			res.Settling++
			return nil
		}
		out[rel] = localFile{size: info.Size(), mtime: info.ModTime()}
		if total += info.Size(); total > MaxBytes || len(out) > MaxFiles {
			return ErrTooLarge
		}
		return nil
	})
	return out, busy, err
}

type round struct {
	f       *Folder
	ctx     context.Context
	root    *os.Root
	base    map[string]agreed
	local   map[string]localFile
	remote  map[string]RemoteFile
	res     *Result
	restore bool
	mark    int64
	marked  bool
	folded  map[string]string

	batch     []Upload
	batchSize int
}

func (r *round) one(rel string) error {
	l, here := r.local[rel]
	rf, there := r.remote[rel]
	a, known := r.base[rel]

	localNew, hash, data, err := false, a.Hash, []byte(nil), error(nil)
	if here && (!known || !l.same(a)) {
		if data, err = r.read(rel); err != nil {
			return ignoreGone(err)
		}
		hash = sum(data)
		localNew = !known || hash != a.Hash
	}
	var theirs []byte
	remoteNew, theirHash := false, a.Hash
	if there && (!known || !sameRemote(rf, a)) {
		if r.f.ReadOnly && !here {
			// The agent's own file in a folder it only reads: left alone.
			delete(r.base, rel)
			return nil
		}
		if theirs, err = r.fetch(rel); err != nil {
			return err
		}
		theirHash = sum(theirs)
		remoteNew = !known || theirHash != a.Hash
	}

	switch {
	case !here && !there:
		delete(r.base, rel)
		return nil
	case here && !there:
		if !known || localNew || r.f.ReadOnly || r.restore {
			if data == nil {
				if data, err = r.read(rel); err != nil {
					return ignoreGone(err)
				}
			}
			return r.push(rel, data)
		}
		return r.discard(rel, l)
	case !here && there:
		if known && !remoteNew {
			if err := r.touch(); err != nil {
				return err
			}
			if err := r.f.Remote.Delete(r.ctx, rel); err != nil {
				return err
			}
			r.res.Changed++
			delete(r.base, rel)
			return nil
		}
		return r.pull(rel, theirs, rf, localFile{}, false)
	}
	// On both sides.
	switch {
	case hash == theirHash:
		r.base[rel] = agreed{hash, l.size, l.mtime.UnixNano(), rf.Size, rf.ModTime}
		return nil
	case localNew && !remoteNew:
		return r.push(rel, data)
	case !localNew && remoteNew:
		if r.f.ReadOnly {
			return nil // stays the agent's until the file here changes
		}
		return r.pull(rel, theirs, rf, l, true)
	default:
		return r.conflict(rel, data, theirs)
	}
}

// conflict keeps both: the person's under the name it has, the agent's beside
// it, named after the agent.
func (r *round) conflict(rel string, mine, theirs []byte) error {
	other := r.freeName(rel)
	r.res.Conflicts = append(r.res.Conflicts, other)
	if r.f.ReadOnly {
		if err := r.f.Remote.Move(r.ctx, rel, other); err != nil {
			return err
		}
	} else if err := r.write(other, theirs); err != nil {
		return err
	}
	return r.push(rel, mine)
}

func (r *round) freeName(rel string) string {
	dir, name := path.Split(rel)
	ext := path.Ext(name)
	stem := strings.TrimSuffix(name, ext)
	if stem == "" {
		stem, ext = name, ""
	}
	who := strings.Map(func(c rune) rune {
		if strings.ContainsRune("/\\:", c) || c < 0x20 {
			return '-'
		}
		return c
	}, r.f.AgentName)
	for n := 1; ; n++ {
		label := who
		if n > 1 {
			label = fmt.Sprintf("%s %d", who, n)
		}
		candidate := dir + stem + " (" + label + ")" + ext
		_, remote := r.remote[candidate]
		if _, taken := r.folded[strings.ToLower(candidate)]; !taken && !remote {
			r.folded[strings.ToLower(candidate)] = candidate
			return candidate
		}
	}
}

func (r *round) push(rel string, data []byte) error {
	r.res.Changed++
	r.batch = append(r.batch, Upload{Rel: rel, Data: data})
	r.batchSize += len(data)
	if len(r.batch) >= batchFiles || r.batchSize >= batchBytes {
		return r.flush()
	}
	return nil
}

// flush sends what has gathered.
func (r *round) flush() error {
	if len(r.batch) == 0 {
		return nil
	}
	batch := r.batch
	r.batch, r.batchSize = nil, 0
	if err := r.touch(); err != nil {
		return err
	}
	done, err := r.f.Remote.Upload(r.ctx, batch)
	if err != nil {
		return err
	}
	at := make(map[string]RemoteFile, len(done))
	for _, d := range done {
		at[d.Rel] = d
	}
	for _, u := range batch {
		l, rf := r.local[u.Rel], at[u.Rel]
		r.base[u.Rel] = agreed{sum(u.Data), l.size, l.mtime.UnixNano(), rf.Size, rf.ModTime}
	}
	return nil
}

// touch raises the copy's mark, once per round and before the first change: a
// state with the change and without the mark would look older than it is.
func (r *round) touch() error {
	if r.marked {
		return nil
	}
	if err := r.f.Remote.Mark(r.ctx, r.mark+1); err != nil {
		return err
	}
	r.mark++
	r.marked = true
	return nil
}

func (r *round) pull(rel string, data []byte, rf RemoteFile, before localFile, replaces bool) error {
	if !replaces {
		// Two names that differ in case only are one file on this disk.
		if taken, ok := r.folded[strings.ToLower(rel)]; ok && taken != rel {
			r.res.Skipped = append(r.res.Skipped, rel)
			return nil
		}
		r.folded[strings.ToLower(rel)] = rel
	}
	// A parent that is a file or a link here has no room for it. Said and left
	// out: one such name must not hold up the rest.
	for dir := path.Dir(rel); dir != "."; dir = path.Dir(dir) {
		if info, err := r.root.Lstat(filepath.FromSlash(dir)); err == nil && !info.IsDir() {
			r.res.Skipped = append(r.res.Skipped, rel)
			return nil
		}
	}
	if info, err := r.root.Lstat(filepath.FromSlash(rel)); err == nil {
		if !replaces || !info.Mode().IsRegular() || info.Size() != before.size || !info.ModTime().Equal(before.mtime) {
			return nil // changed since it was looked at: the next round's
		}
	}
	if err := r.write(rel, data); err != nil {
		return err
	}
	info, err := r.root.Lstat(filepath.FromSlash(rel))
	if err != nil {
		return ignoreGone(err)
	}
	r.res.Changed++
	r.local[rel] = localFile{info.Size(), info.ModTime()}
	r.base[rel] = agreed{sum(data), info.Size(), info.ModTime().UnixNano(), rf.Size, rf.ModTime}
	return nil
}

// write lays a file into the folder: a neighbour first, then the name, so that
// nobody opens half a file.
func (r *round) write(rel string, data []byte) error {
	name := filepath.FromSlash(rel)
	if dir := filepath.Dir(name); dir != "." {
		if err := r.root.MkdirAll(dir, 0o755); err != nil {
			return err
		}
	}
	mode := fs.FileMode(0o644)
	if info, err := r.root.Lstat(name); err == nil && info.Mode().IsRegular() {
		mode = info.Mode().Perm()
	}
	tmp := filepath.Join(filepath.Dir(name), ".covey-"+sum([]byte(rel + r.f.now().String()))[:16])
	if err := r.root.WriteFile(tmp, data, mode); err != nil {
		return err
	}
	if err := r.root.Rename(tmp, name); err != nil {
		_ = r.root.Remove(tmp)
		return err
	}
	return nil
}

func (r *round) discard(rel string, before localFile) error {
	info, err := r.root.Lstat(filepath.FromSlash(rel))
	if err != nil {
		return ignoreGone(err)
	}
	if info.Size() != before.size || !info.ModTime().Equal(before.mtime) {
		return nil
	}
	if r.f.Trash == nil {
		return errors.New("there is no trash to put a deleted file in")
	}
	if err := r.f.Trash(filepath.Join(r.f.Path, filepath.FromSlash(rel))); err != nil {
		return err
	}
	r.res.Changed++
	delete(r.base, rel)
	delete(r.local, rel)
	return nil
}

func (r *round) read(rel string) ([]byte, error) {
	fh, err := r.root.Open(filepath.FromSlash(rel))
	if err != nil {
		return nil, err
	}
	defer fh.Close()
	return io.ReadAll(io.LimitReader(fh, MaxFileSize+1))
}

func (r *round) fetch(rel string) ([]byte, error) {
	var b bytes.Buffer
	if err := r.f.Remote.Download(r.ctx, rel, &b); err != nil {
		return nil, err
	}
	return b.Bytes(), nil
}

func ignoreGone(err error) error {
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	return err
}

func sum(data []byte) string {
	s := sha256.Sum256(data)
	return hex.EncodeToString(s[:])
}

// state is what is kept between rounds.
type state struct {
	Mark  int64             `json:"mark"`
	Files map[string]agreed `json:"files"`
}

func (f *Folder) load() (map[string]agreed, int64, error) {
	raw, err := os.ReadFile(f.StatePath)
	if errors.Is(err, fs.ErrNotExist) {
		return map[string]agreed{}, 0, nil
	}
	if err != nil {
		return nil, 0, err
	}
	var st state
	if json.Unmarshal(raw, &st) != nil || st.Files == nil {
		// Without it both sides are compared by content, which deletes nothing.
		return map[string]agreed{}, st.Mark, nil
	}
	return st.Files, st.Mark, nil
}

func (f *Folder) save(base map[string]agreed, mark int64) error {
	raw, err := json.Marshal(state{Mark: mark, Files: base})
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(f.StatePath), 0o700); err != nil {
		return err
	}
	tmp := f.StatePath + ".new"
	if err := os.WriteFile(tmp, raw, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, f.StatePath)
}
