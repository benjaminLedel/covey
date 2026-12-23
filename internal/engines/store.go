package engines

import (
	"archive/tar"
	"archive/zip"
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

// The store materialises catalogue entries on the machine that starts sandboxes.
//
// It sits on the RUNNER side, not in the sandbox, and that placement is the
// design (spec/26): an engine is the same for every agent on a host, so it is
// fetched once per host and mounted read-only into each sandbox that names it.
// The alternative — one sandbox image per engine — is the multiplication this
// catalogue exists to end, and the agent home, where the download would happen
// once per agent and add to the walk every wake already pays.
//
// What lands here is code that runs inside other people's sandboxes, so three
// properties are structural rather than requested:
//
//   - a layer is written to a temporary directory and renamed into place, and
//     the marker file that declares it complete is written last. A directory
//     without a marker is a crashed install, not an engine;
//   - an artefact is used only after its digest matched what the catalogue
//     promised (§ Digest in spec/26);
//   - a tarball is unpacked with the traversal guard every unpacker needs —
//     these bytes come off a network and into a directory the runner mounts into
//     a container.
type Store struct {
	// Dir is the store root, typically <DataDir>/engines.
	Dir string
	// HTTP for the tarball fetch; nil = a client with a generous timeout (an
	// engine archive is hundreds of megabytes, not a document).
	HTTP *http.Client
	Log  *slog.Logger
	// Npm is the npm binary, overridable for tests and for an installation that
	// keeps node somewhere the PATH does not reach.
	Npm string
	// MaxArtifact caps a download. An engine is not a few megabytes but it is
	// bounded, and an unbounded read from a foreign host is a memory story
	// somebody else writes in their incident report.
	MaxArtifact int64
}

// maxEngineArtifact is the default cap: the largest published agent runtime seen
// is a little under half a gigabyte, and anything past that is not an engine.
const maxEngineArtifact int64 = 1 << 30

// markerFile names the file that makes a directory an installed layer.
const markerFile = ".covey-engine.json"

// LayerRoot is where one engine version lives.
func (s *Store) LayerRoot(engine, version string) string {
	return filepath.Join(s.Dir, safeSegment(engine), safeSegment(version))
}

// Layer is an installed engine, with what a run needs to know about it.
type Layer struct {
	Engine  string
	Version string
	Root    string
	Exec    string
	// RelExec is the executable relative to the layer root, slash-separated —
	// what makes the container path derivable on a host that never saw the
	// tarball. See env.go.
	RelExec     string
	Kind        string
	InstalledAt time.Time
	Release     Release
}

// marker is the layer's own record, written last and read first.
type marker struct {
	Engine      string    `json:"engine"`
	Version     string    `json:"version"`
	Kind        string    `json:"kind"`
	Integrity   string    `json:"integrity,omitempty"`
	Executable  string    `json:"executable"`
	InstalledAt time.Time `json:"installed_at"`
}

// sandboxReadable opens a layer directory to the party that has to run the
// engine.
//
// The runner writes the layer as itself; the sandbox runs as another user (`USER
// agent` in the image), and the layer reaches it as a bind mount. os.MkdirTemp
// creates 0700 and the rename below publishes exactly that mode, so a layer can
// be fetched, digest-checked and installed while nobody but the runner may walk
// into it — the fork answers `permission denied` on a binary that is itself 0755,
// and nothing on the way there says that the file and the directory above it
// disagree. Only the traversal bits are asked for: a store somebody has tightened
// on purpose is left alone as long as the sandbox can enter it.
func sandboxReadable(dir string) error {
	st, err := os.Stat(dir)
	if err != nil {
		return err
	}
	if st.Mode().Perm()&0o055 == 0o055 {
		return nil
	}
	return os.Chmod(dir, 0o755)
}

// Lookup returns an installed layer without going to the network. This is the
// path a start takes when the engine is already there — the common case, and it
// must not depend on a catalogue host being reachable.
func (s *Store) Lookup(engine, version string) (Layer, bool) {
	root := s.LayerRoot(engine, version)
	m, err := readMarker(filepath.Join(root, markerFile))
	if err != nil || m.Executable == "" {
		return Layer{}, false
	}
	ex := filepath.Join(root, filepath.FromSlash(m.Executable))
	if st, err := os.Stat(ex); err != nil || st.IsDir() {
		// Marker says one thing, the file system says another: treat it as not
		// installed rather than as installed-and-broken. Ensure will redo it.
		return Layer{}, false
	}
	// A layer installed by an earlier build stands closed on every host that ever
	// tried one, and an update that fixes the mode for new installs leaves those
	// hosts failing forever — a cache nobody can explain. So the bits are put
	// right here as well, on the path every start takes.
	if err := sandboxReadable(root); err != nil && s.Log != nil {
		s.Log.Warn("engine layer could not be opened for the sandbox",
			"engine", engine, "version", version, "path", root, "err", err)
	}
	return Layer{Engine: engine, Version: version, Root: root, Exec: ex, RelExec: m.Executable,
		Kind: m.Kind, InstalledAt: m.InstalledAt}, true
}

// Auth is what may be offered for one install: the value of the secret the entry
// names, resolved by whoever holds the organisation's secrets. It travels with
// the call and is never stored — not in the layer, not in its marker, not in a
// log line. A zero Auth is the ordinary case: an artefact on the public needs
// nothing, and one behind a login says so rather than asking anonymously.
type Auth struct {
	Secret string
	// Missing is why Secret is empty although the entry names one, as the
	// control plane found it ("is not assigned to this agent", …). Empty =
	// not known, and the refusal says "is not set for this agent" (#443).
	Missing string
}

// Ensure installs the release if it is not standing there already, and returns
// the layer. The returned Exec is a path ON THIS MACHINE; the caller decides
// what the container sees, see ContainerEnv.
func (s *Store) Ensure(ctx context.Context, r Release, auth Auth) (Layer, error) {
	return s.EnsureWatched(ctx, r, auth, nil)
}

// EnsureWatched is Ensure with a running account of what it does.
//
// The step is worth reporting because of its size rather than its rarity: a
// self-contained engine is a hundred and fifty megabytes, and the first wake
// after somebody names that engine is the one that waits for it. Without a word
// during that minute the platform says "starting" — which is the answer it gave
// before the image pull learned to count bytes, and the reason it learned.
//
// The layer already standing here reports Done at once: an install that is a
// cache hit still has to end the phase, or the display shows a step running
// that finished in a millisecond.
func (s *Store) EnsureWatched(ctx context.Context, r Release, auth Auth, watch func(Progress)) (Layer, error) {
	if r.Follow != nil {
		return s.ensureFollowed(ctx, r, auth, watch)
	}
	return s.ensurePinned(ctx, r, auth, watch)
}

// ensurePinned installs exactly the version and digest r names.
func (s *Store) ensurePinned(ctx context.Context, r Release, auth Auth, watch func(Progress)) (Layer, error) {
	say := func(p Progress) {
		if watch != nil {
			watch(p)
		}
	}
	// The cache is consulted before the credential is asked for, so a host that
	// has the layer already does not need one: the second wake of an agent whose
	// organisation later moves the token elsewhere still starts.
	if l, ok := s.Lookup(r.engine, r.Version); ok {
		l.Release = r
		say(Progress{Detail: l.Engine + " " + l.Version + " already on this host", Done: true})
		return l, nil
	}
	if err := r.Valid(); err != nil {
		return Layer{}, err
	}
	if err := os.MkdirAll(s.Dir, 0o755); err != nil {
		return Layer{}, fmt.Errorf("engines: store directory: %w", err)
	}
	root := s.LayerRoot(r.engine, r.Version)
	tmp, err := os.MkdirTemp(s.Dir, safeSegment(r.engine)+"-"+safeSegment(r.Version)+".tmp")
	if err != nil {
		return Layer{}, fmt.Errorf("engines: temp layer: %w", err)
	}
	// Whatever happens below, the temporary directory does not survive it: a
	// failed install leaves no half an engine for the next start to trip over.
	defer os.RemoveAll(tmp)
	// The mode before the content, because the rename below publishes this
	// directory as it stands: 0700 the way os.MkdirTemp creates it would be an
	// engine the sandbox cannot walk into — see sandboxReadable.
	if err := sandboxReadable(tmp); err != nil {
		return Layer{}, fmt.Errorf("engines: layer directory: %w", err)
	}

	say(Progress{Detail: r.engine + " " + r.Version})
	var exe string
	switch r.Kind {
	case KindTarball, KindZip:
		exe, err = s.installTarball(ctx, r, tmp, auth, say)
	case KindFile:
		exe, err = s.installFile(ctx, r, tmp, auth, say)
	case KindNpm:
		exe, err = s.installNpm(ctx, r, tmp, say)
	default:
		err = fmt.Errorf("engines: unknown kind %q", r.Kind)
	}
	if err != nil {
		return Layer{}, err
	}

	m := marker{Engine: r.engine, Version: r.Version, Kind: r.Kind,
		Integrity: r.Integrity, Executable: exe, InstalledAt: time.Now().UTC()}
	body, err := json.MarshalIndent(m, "", "  ")
	if err != nil {
		return Layer{}, err
	}
	if err := os.WriteFile(filepath.Join(tmp, markerFile), body, 0o644); err != nil {
		return Layer{}, fmt.Errorf("engines: marker: %w", err)
	}
	// A previous version of this layer may stand at the target. Rename over it
	// atomically per platform: remove first, then rename — an interrupted
	// install therefore leaves either the old layer with its marker or nothing,
	// never something in between.
	// The engine's own directory first — on a fresh host it is not there yet,
	// and a rename into a missing parent is an error rather than a mkdir.
	if err := os.MkdirAll(filepath.Dir(root), 0o755); err != nil {
		return Layer{}, fmt.Errorf("engines: layer directory: %w", err)
	}
	if err := os.RemoveAll(root); err != nil {
		return Layer{}, fmt.Errorf("engines: retire the old layer: %w", err)
	}
	if err := os.Rename(tmp, root); err != nil {
		return Layer{}, fmt.Errorf("engines: install layer: %w", err)
	}
	ex := filepath.Join(root, filepath.FromSlash(exe))
	say(Progress{Detail: r.engine + " " + r.Version + " installed", Done: true})
	if s.Log != nil {
		s.Log.Info("engine layer installed", "engine", r.engine, "version", r.Version,
			"kind", r.Kind, "path", ex)
	}
	return Layer{Engine: r.engine, Version: r.Version, Root: root, Exec: ex, RelExec: filepath.ToSlash(exe),
		Kind: r.Kind, InstalledAt: m.InstalledAt, Release: r}, nil
}

// installTarball fetches, verifies and unpacks an archive (.tar, .tgz or .zip).
func (s *Store) installTarball(ctx context.Context, r Release, dst string, auth Auth, say func(Progress)) (string, error) {
	body, err := fetchArtifact(ctx, s.HTTP, r, s.cap(), say, auth)
	if err != nil {
		return "", err
	}
	if err := Verify(body, r.Integrity); err != nil {
		return "", fmt.Errorf("engines: %s %s: %w", r.engine, r.Version, err)
	}
	open := unpack
	if r.Kind == KindZip {
		open = unpackZip
	}
	if err := open(body, dst); err != nil {
		return "", fmt.Errorf("engines: %s %s: %w", r.engine, r.Version, err)
	}
	return r.innerExecutable(), nil
}

// installFile lays one artefact down as it arrives: fetch, verify, write it at
// its path inside the layer, executable.
//
// No unpacking and no archive, because that is the point: a publisher who ships
// one file (a single Node bundle is the case this came up for) should be
// referenceable by that file and not have to be repacked by somebody. Repacking
// is where a pin goes stale — it puts a byte sequence of ours, not the
// publisher's, under the digest.
//
// The bytes are already verified here, so the only thing left to distrust is the
// path the entry names. It lands in a directory that is bind-mounted into
// someone else's sandbox, so it is read as what it is allowed to be: a path
// inside the layer. `binary` is otherwise a hint with no consequences (a tarball
// answers with its own executable), which is exactly why it cannot be taken
// literally here.
func (s *Store) installFile(ctx context.Context, r Release, dst string, auth Auth, say func(Progress)) (string, error) {
	body, err := fetchArtifact(ctx, s.HTTP, r, s.cap(), say, auth)
	if err != nil {
		return "", err
	}
	if err := Verify(body, r.Integrity); err != nil {
		return "", fmt.Errorf("engines: %s %s: %w", r.engine, r.Version, err)
	}
	exe := r.innerExecutable()
	if exe == "" {
		// The same default Executable documents for the other kinds: a file lands
		// under bin/ as well, so an entry that names no binary is answered the
		// same way by the two places that have to agree.
		exe = "bin/" + safeSegment(r.engine)
	}
	where := filepath.Join(dst, filepath.FromSlash(exe))
	// filepath.Clean resolves ".." without leaving the root it is given, so an
	// entry that names ../escape is written beside the layer rather than at it —
	// and the comparison is what says so, in the entry's own words.
	cleaned := filepath.Clean(filepath.Join(dst, "x", filepath.FromSlash(exe)))
	if !strings.HasPrefix(cleaned, filepath.Join(dst, "x")+string(os.PathSeparator)) {
		return "", fmt.Errorf("engines: %s %s: binary %q leads out of the layer",
			r.engine, r.Version, r.innerExecutable())
	}
	if err := os.MkdirAll(filepath.Dir(where), 0o755); err != nil {
		return "", fmt.Errorf("engines: %s %s: %w", r.engine, r.Version, err)
	}
	if err := os.WriteFile(where, body, 0o755); err != nil {
		return "", fmt.Errorf("engines: %s %s: %w", r.engine, r.Version, err)
	}
	// A chmod of its own, not the mode WriteFile was given: that one goes through
	// the umask, and a runner started by a service manager with a restrictive one
	// would leave the file executable by nobody but the runner — while the sandbox
	// that has to run it is a different user. An unpacked tarball sets its modes
	// explicitly for the same reason.
	if err := os.Chmod(where, 0o755); err != nil {
		return "", fmt.Errorf("engines: %s %s: %w", r.engine, r.Version, err)
	}
	return filepath.ToSlash(exe), nil
}

// installNpm installs one exact version into a prefix of its own.
//
// Two things here are not optional and are not defaults anyone should want to
// change: the version is spelled out (an npm range would let the registry hand
// over a different build tomorrow than today, which is the whole property a
// catalogue is for), and lifecycle scripts stay disabled unless the entry asks
// for them — see Release.AllowScripts.
func (s *Store) installNpm(ctx context.Context, r Release, dst string, say func(Progress)) (string, error) {
	npm := s.Npm
	if npm == "" {
		npm = "npm"
	}
	if _, err := exec.LookPath(npm); err != nil {
		return "", fmt.Errorf("engines: %s %s needs npm on this host (requires %s): %w",
			r.engine, r.Version, strings.Join(r.Requires, ", "), err)
	}
	target := r.Package + "@" + r.Version
	// No byte figures here, and that is the honest answer rather than a missing
	// detail: npm does not announce what it is about to download. The phase then
	// runs with a duration and no bar — the same statement a home sync makes,
	// where a scan finds out how much there is by walking it.
	say(Progress{Detail: "npm install " + target})
	args := []string{"install", "--global=false", "--no-save", "--no-audit", "--no-fund",
		"--no-update-on-package-install", "--prefix", dst, target}
	if !r.AllowScripts {
		args = append(args, "--ignore-scripts")
	}
	if r.Registry != "" {
		args = append(args, "--registry", r.Registry)
	}
	cmd := exec.CommandContext(ctx, npm, args...)
	// npm wants a cache directory and a HOME. The runner is often started by a
	// service manager with neither writable, and the user cache is not where a
	// runner's downloads belong.
	cmd.Env = append(os.Environ(),
		"npm_config_cache="+filepath.Join(s.Dir, "npm-cache"),
		"HOME="+s.Dir, "NO_UPDATE_NOTIFIER=1", "npm_config_update_notifier=false")
	out, err := cmd.CombinedOutput()
	if err != nil {
		tail := strings.TrimSpace(string(out))
		if len(tail) > 2000 {
			tail = tail[len(tail)-2000:]
		}
		return "", fmt.Errorf("engines: npm install %s: %w — %s", target, err, tail)
	}
	// The version npm actually put down, read back rather than believed: a
	// registry that answers a pinned request with something else must be caught
	// here and not six months later in a run that behaved oddly.
	pj := filepath.Join(dst, "lib", "node_modules", r.Package, "package.json")
	have, err := packageVersion(pj)
	if err != nil {
		return "", fmt.Errorf("engines: %s %s: %w", r.engine, r.Version, err)
	}
	if have != r.Version {
		return "", fmt.Errorf("engines: %s: the registry answered %q with version %q, the catalogue pins %q",
			r.engine, r.Package, have, r.Version)
	}
	return r.innerExecutable(), nil
}

func (s *Store) cap() int64 {
	if s.MaxArtifact > 0 {
		return s.MaxArtifact
	}
	return maxEngineArtifact
}

func readMarker(path string) (*marker, error) {
	body, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var m marker
	if err := json.Unmarshal(body, &m); err != nil {
		return nil, err
	}
	return &m, nil
}

func packageVersion(path string) (string, error) {
	body, err := os.ReadFile(path)
	if err != nil {
		return "", fmt.Errorf("the package was not installed where npm puts it (%s): %w", path, err)
	}
	var doc struct {
		Version string `json:"version"`
	}
	if err := json.Unmarshal(body, &doc); err != nil {
		return "", fmt.Errorf("%s: %w", path, err)
	}
	if doc.Version == "" {
		return "", fmt.Errorf("%s carries no version", path)
	}
	return doc.Version, nil
}

// innerExecutable is Release.Executable with the layer root still to be joined:
// the marker stores the path RELATIVE to the layer, so a store that moves
// between machines still says where its own binary is.
func (r Release) innerExecutable() string {
	return strings.TrimPrefix(strings.TrimPrefix(r.Executable(""), "/"), "/")
}

// safeSegment keeps an engine name and a version usable as a directory name.
// Catalogue content is not hostile by assumption, but it does come from a
// network document and lands in a path the runner builds.
func safeSegment(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9',
			r == '.', r == '-', r == '_':
			b.WriteRune(r)
		default:
			b.WriteRune('_')
		}
	}
	out := strings.Trim(b.String(), ".")
	if out == "" {
		return "_"
	}
	return out
}

// unpackZip is unpack for a zip archive: directories and files, written through
// the root of the layer. A link or anything else is refused.
func unpackZip(body []byte, dst string) error {
	if err := os.MkdirAll(dst, 0o755); err != nil {
		return err
	}
	root, err := os.OpenRoot(dst)
	if err != nil {
		return err
	}
	defer root.Close()
	zr, err := zip.NewReader(bytes.NewReader(body), int64(len(body)))
	if err != nil {
		return fmt.Errorf("not a readable zip archive: %w", err)
	}
	for _, e := range zr.File {
		name := filepath.FromSlash(strings.TrimSuffix(e.Name, "/"))
		if !filepath.IsLocal(name) {
			return fmt.Errorf("archive entry %q would land outside the layer", e.Name)
		}
		if e.Mode().IsDir() {
			if err := root.MkdirAll(name, 0o755); err != nil {
				return fmt.Errorf("archive entry %q: %w", e.Name, err)
			}
			continue
		}
		if !e.Mode().IsRegular() {
			return fmt.Errorf("archive entry %q is of an unsupported type", e.Name)
		}
		if err := writeZipped(root, name, e); err != nil {
			return fmt.Errorf("archive entry %q: %w", e.Name, err)
		}
	}
	return nil
}

func writeZipped(root *os.Root, name string, e *zip.File) error {
	if err := root.MkdirAll(filepath.Dir(name), 0o755); err != nil {
		return err
	}
	in, err := e.Open()
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := root.OpenFile(name, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, e.Mode().Perm()|0o600)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil { // #nosec G110 -- the archive is pinned by its digest
		out.Close()
		return err
	}
	return out.Close()
}

// unpack lays a tar archive (optionally gzip-compressed) into dst. Every entry
// that would land outside dst is refused — this is the guard every untar needs
// and the reason the archive is read here rather than handed to a shell.
func unpack(body []byte, dst string) error {
	if err := os.MkdirAll(dst, 0o755); err != nil {
		return err
	}
	// Everything is written THROUGH this root. os.Root resolves each path
	// inside the kernel and refuses anything that leaves it — a link included,
	// and a link that is swapped in between the check and the write included
	// too. That window is the reason this is not a check beside the write:
	// internal/sandboxfs took the same step for the same reason, and the
	// archive here is the one place where an attacker writes the paths.
	root, err := os.OpenRoot(dst)
	if err != nil {
		return err
	}
	defer root.Close()

	// Gzip or plain tar, and the rewind is the point: gzip.NewReader reads the
	// magic before it decides, so a plain .tar handed on unchanged reaches the
	// tar reader ten bytes short and dies as "invalid tar header" — a broken
	// archive, said about one that is fine.
	roh := bytes.NewReader(body)
	read := io.Reader(roh)
	if gz, err := gzip.NewReader(roh); err == nil {
		defer gz.Close()
		read = gz
	} else if _, err := roh.Seek(0, io.SeekStart); err != nil {
		return err
	}
	tr := tar.NewReader(read)
	for {
		h, err := tr.Next()
		if err == io.EOF {
			return nil
		}
		if err != nil {
			return fmt.Errorf("not a readable tar archive: %w", err)
		}
		// Still refused here rather than left to the root: the message says
		// which entry of which archive is at fault, and an entry that names
		// itself ".." is a broken archive, not a path that happens to fail.
		name := filepath.Clean(h.Name)
		if name == "." || name == ".." || strings.HasPrefix(name, ".."+string(filepath.Separator)) ||
			filepath.IsAbs(name) || strings.Contains(h.Name, "://") {
			return fmt.Errorf("archive entry %q would land outside the layer", h.Name)
		}
		switch h.Typeflag {
		case tar.TypeDir:
			if err := root.MkdirAll(name, 0o755); err != nil {
				return fmt.Errorf("archive entry %q: %w", h.Name, err)
			}
		case tar.TypeReg:
			mode := os.FileMode(h.Mode & 0o777)
			if mode == 0 {
				mode = 0o644
			}
			if err := root.MkdirAll(filepath.Dir(name), 0o755); err != nil {
				return fmt.Errorf("archive entry %q: %w", h.Name, err)
			}
			f, err := root.OpenFile(name, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, mode)
			if err != nil {
				return fmt.Errorf("archive entry %q: %w", h.Name, err)
			}
			if _, err := io.Copy(f, tr); err != nil {
				f.Close()
				return err
			}
			f.Close()
		case tar.TypeSymlink:
			// A link whose target escapes the layer would be a way out written
			// into the very directory that gets mounted into a sandbox. The
			// obvious shapes are refused with a sentence somebody can read;
			// what the root then still refuses is the rest.
			if filepath.IsAbs(h.Linkname) || strings.Contains(h.Linkname, "..") {
				return fmt.Errorf("archive entry %q links out of the layer", h.Name)
			}
			if err := root.MkdirAll(filepath.Dir(name), 0o755); err != nil {
				return fmt.Errorf("archive entry %q: %w", h.Name, err)
			}
			if err := root.Symlink(h.Linkname, name); err != nil {
				return fmt.Errorf("archive entry %q links out of the layer: %w", h.Name, err)
			}
		default:
			// Devices, FIFOs, hard links: nothing an agent runtime ships needs,
			// and each one a way to reach further than the layer.
			return fmt.Errorf("archive entry %q is of an unsupported type", h.Name)
		}
	}
}
