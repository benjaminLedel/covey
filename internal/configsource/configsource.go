// Package configsource keeps where an organisation's configuration comes from
// (#915, spec/02): from the interface, or from a repository. In the second case
// the configuration is closed to everybody except the API key that applies the
// repository.
package configsource

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// ErrHeld: another key applies this organisation's configuration.
var ErrHeld = errors.New("another API key applies this organisation's configuration — an org_admin opens it under Organization first")

// Source is the repository an organisation is managed from.
type Source struct {
	Repository string
	// KeyID is the key that applies it, uuid.Nil when that key is gone.
	KeyID uuid.UUID
	// Connection: no key applies it but the connection covey keeps itself
	// (#982).
	Connection bool
	Since      time.Time
}

// ClosedTo reports whether a caller may not change the configuration. keyID is
// uuid.Nil for a browser session and for an agent; connection says that the
// change is part of applying the connected repository.
func (s *Source) ClosedTo(keyID uuid.UUID, connection bool) bool {
	switch {
	case s == nil:
		return false
	case s.Connection:
		return !connection
	}
	return keyID == uuid.Nil || keyID != s.KeyID
}

// Reason is what somebody reads who tried to change it.
func (s *Source) Reason() string {
	return "this organisation's configuration comes from " + s.Repository + " — change it there"
}

// Validate accepts a web address only: the interface links to it.
func Validate(repository string) (string, error) {
	repository = strings.TrimSpace(repository)
	u, err := url.Parse(repository)
	if err != nil || u.Host == "" || (u.Scheme != "http" && u.Scheme != "https") {
		return "", fmt.Errorf("%q is not the web address of a repository (https://…)", repository)
	}
	if u.User != nil {
		return "", errors.New("the address of the repository carries a credential — leave it out, everybody in the organisation can read it")
	}
	return repository, nil
}

// Get reads the source; nil means the configuration is kept in the interface.
func Get(ctx context.Context, pool *pgxpool.Pool, orgID uuid.UUID) (*Source, error) {
	var s Source
	var key *uuid.UUID
	err := pool.QueryRow(ctx, "SELECT repository, key_id, since, connection FROM org_config_source WHERE org_id=$1", orgID).
		Scan(&s.Repository, &key, &s.Since, &s.Connection)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if key != nil {
		s.KeyID = *key
	}
	return &s, nil
}

// Close hands the configuration to a key. Only its holder may change the
// address afterwards.
func Close(ctx context.Context, pool *pgxpool.Pool, orgID, keyID uuid.UUID, repository string) error {
	tag, err := pool.Exec(ctx, `INSERT INTO org_config_source (org_id, repository, key_id) VALUES ($1, $2, $3)
		ON CONFLICT (org_id) DO UPDATE SET repository = EXCLUDED.repository
		WHERE org_config_source.key_id = EXCLUDED.key_id`, orgID, repository, keyID)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrHeld
	}
	return err
}

// CloseByConnection hands the configuration to the connected repository.
func CloseByConnection(ctx context.Context, pool *pgxpool.Pool, orgID uuid.UUID, repository string) error {
	tag, err := pool.Exec(ctx, `INSERT INTO org_config_source (org_id, repository, connection) VALUES ($1, $2, true)
		ON CONFLICT (org_id) DO UPDATE SET repository = EXCLUDED.repository
		WHERE org_config_source.connection`, orgID, repository)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrHeld
	}
	return err
}

// Open gives the configuration back to the interface.
func Open(ctx context.Context, pool *pgxpool.Pool, orgID uuid.UUID) error {
	_, err := pool.Exec(ctx, "DELETE FROM org_config_source WHERE org_id=$1", orgID)
	return err
}
