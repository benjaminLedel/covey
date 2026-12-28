// Package orgrepo connects an organisation to the repository that describes it
// (#982, spec/02): where it lies, how it is read, what was applied last. What
// the directory means and how it is applied is internal/orgconfig.
package orgrepo

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"path"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"covey/internal/configsource"
	"covey/internal/secrets/sealbox"
)

// Providers whose API is spoken.
const (
	GitHub = "github"
	GitLab = "gitlab"
)

// ErrBusy: a run is under way for this organisation.
var ErrBusy = errors.New("the repository is being applied right now")

// Connection is what an organisation is connected to.
type Connection struct {
	Provider    string     `json:"provider"`
	URL         string     `json:"url"`
	Branch      string     `json:"branch"`
	Subdir      string     `json:"subdir"`
	HasToken    bool       `json:"has_token"`
	ConnectedAt time.Time  `json:"connected_at"`
	Commit      string     `json:"applied_commit"`
	AppliedAt   *time.Time `json:"applied_at"`
	AppliedBy   string     `json:"applied_by"`
	Error       string     `json:"last_error"`
	ErrorAt     *time.Time `json:"last_error_at"`

	token string
}

// Clean checks what somebody entered and puts it into the stored form.
func (c Connection) Clean() (Connection, error) {
	repository, err := configsource.Validate(c.URL)
	if err != nil {
		return c, err
	}
	u, err := url.Parse(repository)
	if err != nil {
		return c, err
	}
	if u.Scheme != "https" {
		return c, errors.New("the address of the repository has to start with https:// — the token would travel in the clear otherwise")
	}
	u.RawQuery, u.Fragment, u.RawPath = "", "", ""
	u.Host = strings.ToLower(u.Host)
	u.Path = "/" + strings.TrimSuffix(strings.Trim(u.Path, "/"), ".git")
	parts := strings.Split(strings.Trim(u.Path, "/"), "/")
	for _, p := range parts {
		if p == "" || p == "." || p == ".." || p == "-" {
			return c, errors.New("the address has to be that of the repository itself, like https://github.com/acme/covey-config")
		}
	}
	if c.Provider == "" {
		c.Provider = GitLab
		if strings.Contains(u.Host, "github") {
			c.Provider = GitHub
		}
	}
	switch {
	case c.Provider != GitHub && c.Provider != GitLab:
		return c, fmt.Errorf("unknown provider %q (github or gitlab)", c.Provider)
	case len(parts) < 2, c.Provider == GitHub && len(parts) != 2:
		return c, errors.New("the address has to be that of the repository itself, like https://github.com/acme/covey-config")
	}
	c.URL = u.String()
	if c.Branch = strings.TrimSpace(c.Branch); c.Branch == "" {
		c.Branch = "main"
	}
	if len(c.Branch) > 200 || strings.ContainsAny(c.Branch, " \t\n\\?#%") || strings.Contains(c.Branch, "..") {
		return c, fmt.Errorf("%q is not the name of a branch", c.Branch)
	}
	c.Subdir = strings.Trim(strings.TrimSpace(c.Subdir), "/")
	if c.Subdir != "" && (path.Clean(c.Subdir) != c.Subdir || strings.HasPrefix(c.Subdir, "..")) {
		return c, fmt.Errorf("%q is not a directory in the repository", c.Subdir)
	}
	return c, nil
}

// SameHost tells whether a stored token may go to the new address as well.
func (c Connection) SameHost(o Connection) bool {
	a, errA := url.Parse(c.URL)
	b, errB := url.Parse(o.URL)
	return errA == nil && errB == nil && a.Host == b.Host && c.Provider == o.Provider
}

// WithToken is the connection with the token it is read with.
func (c Connection) WithToken(token string) Connection {
	c.token, c.HasToken = token, token != ""
	return c
}

// Moved is o read with c's token.
func (c Connection) Moved(o Connection) Connection { return o.WithToken(c.token) }

// Store keeps the connections.
type Store struct {
	Pool *pgxpool.Pool
	Box  *sealbox.Box
}

func aad(orgID uuid.UUID) []byte { return []byte("org_repository|" + orgID.String()) }

// Get reads the connection, with its token; nil means there is none.
func (s *Store) Get(ctx context.Context, orgID uuid.UUID) (*Connection, error) {
	var c Connection
	var nonce, sealed []byte
	err := s.Pool.QueryRow(ctx, `SELECT provider, url, branch, subdir, token_nonce, token_sealed, connected_at,
		applied_commit, applied_at, applied_by, last_error, last_error_at FROM org_repository WHERE org_id=$1`, orgID).
		Scan(&c.Provider, &c.URL, &c.Branch, &c.Subdir, &nonce, &sealed, &c.ConnectedAt,
			&c.Commit, &c.AppliedAt, &c.AppliedBy, &c.Error, &c.ErrorAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if len(sealed) > 0 {
		if c.token, err = s.Box.Open("the repository's token", aad(orgID), nonce, sealed); err != nil {
			return nil, err
		}
		c.HasToken = true
	}
	return &c, nil
}

// Put connects an organisation. What was applied before is forgotten when the
// connection leads somewhere else.
func (s *Store) Put(ctx context.Context, orgID uuid.UUID, c Connection) error {
	var nonce, sealed []byte
	if c.token != "" {
		var err error
		if nonce, sealed, err = s.Box.Seal(aad(orgID), c.token); err != nil {
			return err
		}
	}
	_, err := s.Pool.Exec(ctx, `INSERT INTO org_repository (org_id, provider, url, branch, subdir, token_nonce, token_sealed)
		VALUES ($1,$2,$3,$4,$5,$6,$7)
		ON CONFLICT (org_id) DO UPDATE SET provider=$2, url=$3, branch=$4, subdir=$5, token_nonce=$6, token_sealed=$7,
			last_error='', last_error_at=NULL,
			applied_commit = CASE WHEN (org_repository.url, org_repository.branch, org_repository.subdir) = ($3,$4,$5) THEN org_repository.applied_commit ELSE '' END,
			applied_at = CASE WHEN (org_repository.url, org_repository.branch, org_repository.subdir) = ($3,$4,$5) THEN org_repository.applied_at END,
			applied_by = CASE WHEN (org_repository.url, org_repository.branch, org_repository.subdir) = ($3,$4,$5) THEN org_repository.applied_by ELSE '' END`,
		orgID, c.Provider, c.URL, c.Branch, c.Subdir, nonce, sealed)
	return err
}

// Remove disconnects and gives the configuration back, if the connection held it.
func (s *Store) Remove(ctx context.Context, orgID uuid.UUID) error {
	return pgx.BeginFunc(ctx, s.Pool, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `DELETE FROM org_config_source WHERE org_id=$1 AND connection`, orgID); err != nil {
			return err
		}
		_, err := tx.Exec(ctx, `DELETE FROM org_repository WHERE org_id=$1`, orgID)
		return err
	})
}

// Applied notes how a run ended.
func (s *Store) Applied(ctx context.Context, orgID uuid.UUID, commit, by string, failed error) error {
	if failed != nil {
		_, err := s.Pool.Exec(ctx, `UPDATE org_repository SET last_error=$2, last_error_at=now() WHERE org_id=$1`, orgID, failed.Error())
		return err
	}
	_, err := s.Pool.Exec(ctx, `UPDATE org_repository SET applied_commit=$2, applied_at=now(), applied_by=$3,
		last_error='', last_error_at=NULL WHERE org_id=$1`, orgID, commit, by)
	return err
}

// Exclusive runs f while no other run of the organisation can, on any instance.
func (s *Store) Exclusive(ctx context.Context, orgID uuid.UUID, f func() error) error {
	conn, err := s.Pool.Acquire(ctx)
	if err != nil {
		return err
	}
	defer conn.Release()
	var got bool
	if err := conn.QueryRow(ctx, `SELECT pg_try_advisory_lock(hashtext('org_repository'), hashtext($1))`, orgID.String()).Scan(&got); err != nil {
		return err
	}
	if !got {
		return ErrBusy
	}
	defer func() {
		// A connection that cannot give the lock back must not return to the
		// pool with it.
		c, cancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
		defer cancel()
		if _, err := conn.Exec(c, `SELECT pg_advisory_unlock(hashtext('org_repository'), hashtext($1))`, orgID.String()); err != nil {
			_ = conn.Conn().Close(c)
		}
	}()
	return f()
}
