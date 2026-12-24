package store

import (
	"context"
	"errors"
	"fmt"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"covey/internal/access"
	"covey/internal/identity"
)

// A personal runner is a person's own computer (#885): the desktop app connects
// it, and it takes the agents its owner put there and nobody else's.

// ErrPersonalOff: the organisation does not let agents work on people's own
// computers.
var ErrPersonalOff = errors.New("this organisation does not let agents work on personal computers — an administrator can allow it in the access settings")

// PersonalAllowed reads the organisation's switch.
func (s *Store) PersonalAllowed(ctx context.Context, orgID uuid.UUID) (bool, error) {
	var on bool
	err := s.pool.QueryRow(ctx, `SELECT personal_computers FROM organizations WHERE id = $1`, orgID).Scan(&on)
	return on, err
}

// CreatePersonal registers a computer for its owner and returns its token, in
// the clear this once. There is no registration token in between: the person is
// signed in, and what they register is theirs.
func (s *Store) CreatePersonal(ctx context.Context, orgID, ownerID uuid.UUID, name string) (Runner, string, error) {
	on, err := s.PersonalAllowed(ctx, orgID)
	if err != nil {
		return Runner{}, "", err
	}
	if !on {
		return Runner{}, "", ErrPersonalOff
	}
	token, err := NewToken()
	if err != nil {
		return Runner{}, "", err
	}
	r, err := scan(s.pool.QueryRow(ctx,
		`INSERT INTO runners (id, org_id, kind, name, token_hash, description, tags, owner_id)
		 VALUES ($1,$2,'remote',$3,$4,'','{}',$5) RETURNING `+columns,
		uuid.New(), orgID, name, HashToken(token), ownerID))
	return r, token, err
}

// ListPersonal are the computers of one person.
func (s *Store) ListPersonal(ctx context.Context, orgID, ownerID uuid.UUID) ([]Runner, error) {
	rows, err := s.pool.Query(ctx,
		`SELECT `+columns+` FROM runners WHERE org_id = $1 AND owner_id = $2 ORDER BY created_at`, orgID, ownerID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Runner{}
	for rows.Next() {
		r, err := scan(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

// DeletePersonal takes one's own computer off again.
func (s *Store) DeletePersonal(ctx context.Context, orgID, ownerID, id uuid.UUID) error {
	tag, err := s.pool.Exec(ctx,
		`DELETE FROM runners WHERE id = $1 AND org_id = $2 AND owner_id = $3`, id, orgID, ownerID)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return err
}

// HostOf is the computer an agent is placed on, or nil.
func (s *Store) HostOf(ctx context.Context, agentID uuid.UUID) (*Runner, error) {
	r, err := scan(s.pool.QueryRow(ctx,
		`SELECT `+prefixed("r")+` FROM runners r JOIN agents a ON a.host_runner_id = r.id WHERE a.id = $1`, agentID))
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return &r, nil
}

// Hosts are the people's computers the organisation's agents are placed on, by
// agent. An agent that is missing works on the organisation's own hosts.
func (s *Store) Hosts(ctx context.Context, orgID uuid.UUID) (map[uuid.UUID]Runner, error) {
	rows, err := s.pool.Query(ctx,
		`SELECT a.id, r.id, r.name, r.owner_id FROM agents a JOIN runners r ON r.id = a.host_runner_id
		  WHERE a.org_id = $1`, orgID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[uuid.UUID]Runner{}
	for rows.Next() {
		var agent uuid.UUID
		r := Runner{OrgID: orgID}
		if err := rows.Scan(&agent, &r.ID, &r.Name, &r.OwnerID); err != nil {
			return nil, err
		}
		out[agent] = r
	}
	return out, rows.Err()
}

// Owners are the names of the people the organisation's personal computers
// belong to, by runner.
func (s *Store) Owners(ctx context.Context, orgID uuid.UUID) (map[uuid.UUID]string, error) {
	rows, err := s.pool.Query(ctx,
		`SELECT r.id, COALESCE(NULLIF(h.display_name, ''), h.email) FROM runners r JOIN humans h ON h.id = r.owner_id
		  WHERE r.org_id = $1`, orgID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[uuid.UUID]string{}
	for rows.Next() {
		var id uuid.UUID
		var name string
		if err := rows.Scan(&id, &name); err != nil {
			return nil, err
		}
		out[id] = name
	}
	return out, rows.Err()
}

// SetHost places an agent on a person's computer, or with nil takes it off.
// Only the owner's own computer can be named: nobody puts an agent on somebody
// else's.
func (s *Store) SetHost(ctx context.Context, orgID, agentID, ownerID uuid.UUID, runnerID *uuid.UUID) error {
	if runnerID == nil {
		_, err := s.pool.Exec(ctx,
			`UPDATE agents SET host_runner_id = NULL WHERE id = $1 AND org_id = $2`, agentID, orgID)
		return err
	}
	on, err := s.PersonalAllowed(ctx, orgID)
	if err != nil {
		return err
	}
	if !on {
		return ErrPersonalOff
	}
	tag, err := s.pool.Exec(ctx,
		`UPDATE agents SET host_runner_id = r.id FROM runners r
		  WHERE agents.id = $1 AND agents.org_id = $2
		    AND r.id = $3 AND r.org_id = $2 AND r.owner_id = $4`, agentID, orgID, *runnerID, ownerID)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return err
}

// Placement answers the pool before every start: the one host this agent may
// start on, or uuid.Nil for any of the organisation's.
//
// Asked at the start and not only when the agent was placed, because all of it
// can change in between: the switch goes off, the owner is no longer
// responsible for the agent. Then the agent does not start there, and nowhere
// else either — what it works with lies on that computer, and moving it is
// somebody's decision.
func (s *Store) Placement(levels *access.Store) func(ctx context.Context, agentID uuid.UUID) (uuid.UUID, error) {
	return func(ctx context.Context, agentID uuid.UUID) (uuid.UUID, error) {
		var runnerID, ownerID, orgID uuid.UUID
		var role string
		var on bool
		err := s.pool.QueryRow(ctx, `
			SELECT r.id, h.id, a.org_id, h.role, o.personal_computers
			  FROM agents a
			  JOIN runners r ON r.id = a.host_runner_id
			  JOIN humans h ON h.id = r.owner_id
			  JOIN organizations o ON o.id = a.org_id
			 WHERE a.id = $1`, agentID).Scan(&runnerID, &ownerID, &orgID, &role, &on)
		if errors.Is(err, pgx.ErrNoRows) {
			return uuid.Nil, nil
		}
		if err != nil {
			return uuid.Nil, err
		}
		if !on {
			return uuid.Nil, ErrPersonalOff
		}
		acc, _, err := levels.For(ctx, orgID, ownerID, identity.NormalizeRole(role), agentID)
		if err != nil {
			return uuid.Nil, err
		}
		if acc.Level < access.Own {
			return uuid.Nil, fmt.Errorf("the owner of the computer this agent works on is no longer responsible for it")
		}
		return runnerID, nil
	}
}

// IsPersonal is what the pool asks when a runner connects.
func (s *Store) IsPersonal(ctx context.Context, id uuid.UUID) (bool, error) {
	var personal bool
	err := s.pool.QueryRow(ctx, `SELECT owner_id IS NOT NULL FROM runners WHERE id = $1`, id).Scan(&personal)
	return personal, err
}
