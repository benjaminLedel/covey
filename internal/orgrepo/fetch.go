package orgrepo

import (
	"archive/tar"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"strings"
	"time"

	"covey/internal/netguard"
)

// Limits of a fetch. A configuration is text and a few pictures; these leave
// it plenty of room and a wrong address little.
const (
	maxArchive  = 20 << 20
	maxUnpacked = 60 << 20
	maxFile     = 5 << 20
	maxFiles    = 5000
	fetchWithin = 2 * time.Minute
)

// Commit is the state of a branch.
type Commit struct {
	ID    string `json:"id"`
	Title string `json:"title"`
}

// Fetcher reads repositories through their provider's API. covey runs no git:
// one commit's files are all it needs.
type Fetcher struct {
	// HTTP replaces the client, in tests. nil means one that does not reach
	// the control plane's own host (netguard).
	HTTP *http.Client
}

func (f *Fetcher) client() *http.Client {
	c := http.Client{Transport: netguard.Transport(), Timeout: fetchWithin}
	if f.HTTP != nil {
		c = *f.HTTP
	}
	// The archive may lie on another host of the provider. net/http leaves the
	// token out there; what stays to be refused is a step down to http.
	c.CheckRedirect = func(req *http.Request, via []*http.Request) error {
		if req.URL.Scheme != "https" {
			return errors.New("the repository redirects to an address without https")
		}
		if len(via) >= 5 {
			return errors.New("too many redirects")
		}
		return nil
	}
	return &c
}

// api is the address of the repository in its provider's API.
func (c Connection) api() (string, error) {
	u, err := url.Parse(c.URL)
	if err != nil {
		return "", err
	}
	name := strings.Trim(u.Path, "/")
	switch {
	case c.Provider == GitLab:
		return "https://" + u.Host + "/api/v4/projects/" + url.PathEscape(name) + "/repository", nil
	case u.Host == "github.com":
		return "https://api.github.com/repos/" + name, nil
	default:
		return "https://" + u.Host + "/api/v3/repos/" + name, nil
	}
}

func (f *Fetcher) get(ctx context.Context, c Connection, address string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(netguard.Guard(ctx), http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}
	req.Header.Set("User-Agent", "covey")
	resp, err := f.client().Do(req)
	if err != nil {
		return nil, fmt.Errorf("the repository cannot be reached: %w", err)
	}
	if resp.StatusCode == http.StatusOK {
		return resp, nil
	}
	resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusUnauthorized, http.StatusForbidden:
		return nil, fmt.Errorf("the repository refuses the token (HTTP %d) — it needs the right to read this repository", resp.StatusCode)
	case http.StatusNotFound:
		// Both answer this for a private repository as well.
		return nil, fmt.Errorf("there is no such repository or branch %q, or the token may not see it", c.Branch)
	}
	return nil, fmt.Errorf("the repository answers HTTP %d", resp.StatusCode)
}

// Head is the newest commit of the connected branch.
func (f *Fetcher) Head(ctx context.Context, c Connection) (Commit, error) {
	base, err := c.api()
	if err != nil {
		return Commit{}, err
	}
	branch := url.PathEscape(c.Branch)
	resp, err := f.get(ctx, c, base+"/commits/"+branch)
	if err != nil {
		return Commit{}, err
	}
	defer resp.Body.Close()
	var in struct {
		SHA    string `json:"sha"`
		ID     string `json:"id"`
		Title  string `json:"title"`
		Commit struct {
			Message string `json:"message"`
		} `json:"commit"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, maxFile)).Decode(&in); err != nil {
		return Commit{}, errors.New("the answer is not that of a GitHub or GitLab — is the provider right?")
	}
	out := Commit{ID: in.SHA, Title: in.Commit.Message}
	if c.Provider == GitLab {
		out = Commit{ID: in.ID, Title: in.Title}
	}
	if !IsCommit(out.ID) {
		return Commit{}, errors.New("the answer names no commit — is the provider right?")
	}
	out.Title, _, _ = strings.Cut(out.Title, "\n")
	return out, nil
}

// IsCommit tells whether s has the form of a full commit id.
func IsCommit(s string) bool {
	return (len(s) == 40 || len(s) == 64) && strings.Trim(s, "0123456789abcdef") == ""
}

// Download puts the connected directory as of a commit into dir.
func (f *Fetcher) Download(ctx context.Context, c Connection, commit, dir string) error {
	base, err := c.api()
	if err != nil {
		return err
	}
	address := base + "/tarball/" + commit
	if c.Provider == GitLab {
		address = base + "/archive.tar.gz?sha=" + commit
	}
	resp, err := f.get(ctx, c, address)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	return unpack(resp.Body, c.Subdir, dir)
}

// unpack takes the regular files below subdir. Everything else — links above
// all — stays out: a configuration has no use for it, and a link could lead to
// a file of this machine.
func unpack(r io.Reader, subdir, dir string) error {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	packed := &io.LimitedReader{R: r, N: maxArchive + 1}
	gz, err := gzip.NewReader(packed)
	if err != nil {
		return errors.New("the repository's archive is not readable")
	}
	tr := tar.NewReader(gz)
	var files int
	var total int64
	for {
		h, err := tr.Next()
		if packed.N <= 0 {
			return fmt.Errorf("the repository is larger than %d MB packed", maxArchive>>20)
		}
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return fmt.Errorf("the repository's archive is not readable: %w", err)
		}
		// The first part is a folder the provider puts around it.
		_, name, ok := strings.Cut(path.Clean(h.Name), "/")
		if !ok || h.Typeflag != tar.TypeReg {
			continue
		}
		if subdir != "" {
			if name, ok = strings.CutPrefix(name, subdir+"/"); !ok {
				continue
			}
		}
		if h.Size > maxFile {
			return fmt.Errorf("%s is larger than %d MB", name, maxFile>>20)
		}
		if files, total = files+1, total+h.Size; files > maxFiles || total > maxUnpacked {
			return fmt.Errorf("the repository has more than %d files or %d MB — connect the directory that holds the configuration", maxFiles, maxUnpacked>>20)
		}
		if err := root.MkdirAll(path.Dir(name), 0o700); err != nil {
			return err
		}
		out, err := root.OpenFile(name, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o600)
		if err != nil {
			return err
		}
		_, err = io.Copy(out, tr)
		if cerr := out.Close(); err == nil {
			err = cerr
		}
		if err != nil {
			return fmt.Errorf("the repository's archive is not readable: %w", err)
		}
	}
	if files == 0 && subdir != "" {
		return fmt.Errorf("there is no directory %q in the repository", subdir)
	}
	return nil
}
