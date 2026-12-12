package access

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// Store reads the facts the computation needs and writes visibility, grants
// and break glass.
type Store struct {
	pool *pgxpool.Pool
}

func NewStore(pool *pgxpool.Pool) *Store { return &Store{pool: pool} }

// ErrInvalid is a request the store refuses on its own terms.
var ErrInvalid = errors.New("invalid")

// ModelOf reads the organisation's switch. Anything unreadable is an error,
// not a guess: callers refuse rather than open.
func (s *Store) ModelOf(ctx context.Context, orgID uuid.UUID) (Model, error) {
	var m string
	if err := s.pool.QueryRow(ctx, `SELECT access_model FROM organizations WHERE id=$1`, orgID).Scan(&m); err != nil {
		return "", err
	}
	if Model(m) == ModelScoped {
		return ModelScoped, nil
	}
	return ModelOpen, nil
}

// SetModel switches the organisation.
func (s *Store) SetModel(ctx context.Context, orgID uuid.UUID, m Model) error {
	if m != ModelOpen && m != ModelScoped {
		return fmt.Errorf("%w: access model %q", ErrInvalid, m)
	}
	_, err := s.pool.Exec(ctx, `UPDATE organizations SET access_model=$2 WHERE id=$1`, orgID, string(m))
	return err
}

// SeatOf loads a seat with the departments it belongs to and leads.
func (s *Store) SeatOf(ctx context.Context, orgID, humanID uuid.UUID, role string) (Seat, error) {
	seat := Seat{ID: humanID, Role: role, Departments: map[uuid.UUID]bool{}}
	rows, err := s.pool.Query(ctx, `
		SELECT department_id FROM humans WHERE id=$1 AND org_id=$2 AND department_id IS NOT NULL
		UNION
		SELECT l.department_id FROM department_leads l
		  JOIN departments d ON d.id = l.department_id
		 WHERE l.human_id=$1 AND d.org_id=$2`, humanID, orgID)
	if err != nil {
		return seat, err
	}
	defer rows.Close()
	for rows.Next() {
		var d uuid.UUID
		if err := rows.Scan(&d); err != nil {
			return seat, err
		}
		seat.Departments[d] = true
	}
	return seat, rows.Err()
}

const factCols = `a.id, a.owner_id, a.supervisor_id, a.department_id, a.visibility, a.visibility_level`

func scanFacts(row pgx.Row) (AgentFacts, error) {
	var f AgentFacts
	var vis, lvl string
	if err := row.Scan(&f.ID, &f.OwnerID, &f.SupervisorID, &f.DepartmentID, &vis, &lvl); err != nil {
		return f, err
	}
	f.Visibility = Visibility(vis)
	f.VisibilityLevel = ParseGrantLevel(lvl)
	if f.VisibilityLevel > Work {
		f.VisibilityLevel = Work
	}
	return f, nil
}

func (s *Store) grants(ctx context.Context, orgID uuid.UUID, agentID *uuid.UUID) ([]Grant, error) {
	q := `SELECT agent_id, subject_kind, subject_id, level FROM agent_grants WHERE org_id=$1`
	args := []any{orgID}
	if agentID != nil {
		q += ` AND agent_id=$2`
		args = append(args, *agentID)
	}
	rows, err := s.pool.Query(ctx, q, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Grant
	for rows.Next() {
		var g Grant
		var lvl string
		if err := rows.Scan(&g.AgentID, &g.SubjectKind, &g.SubjectID, &lvl); err != nil {
			return nil, err
		}
		g.Level = ParseGrantLevel(lvl)
		out = append(out, g)
	}
	return out, rows.Err()
}

func (s *Store) breakGlass(ctx context.Context, humanID uuid.UUID) (map[uuid.UUID]bool, error) {
	rows, err := s.pool.Query(ctx, `SELECT agent_id FROM agent_break_glass
		WHERE human_id=$1 AND expires_at > now()`, humanID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[uuid.UUID]bool{}
	for rows.Next() {
		var id uuid.UUID
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		out[id] = true
	}
	return out, rows.Err()
}

// For is the access of one seat to one agent of its organisation, and the
// organisation's model.
func (s *Store) For(ctx context.Context, orgID, humanID uuid.UUID, role string, agentID uuid.UUID) (Access, Model, error) {
	m, err := s.ModelOf(ctx, orgID)
	if err != nil {
		return Access{}, "", err
	}
	if m == ModelOpen {
		return Compute(m, Seat{ID: humanID, Role: role}, AgentFacts{ID: agentID}, nil, false), m, nil
	}
	seat, err := s.SeatOf(ctx, orgID, humanID, role)
	if err != nil {
		return Access{}, m, err
	}
	f, err := scanFacts(s.pool.QueryRow(ctx, `SELECT `+factCols+` FROM agents a WHERE a.id=$1 AND a.org_id=$2`, agentID, orgID))
	if err != nil {
		return Access{}, m, err
	}
	gs, err := s.grants(ctx, orgID, &agentID)
	if err != nil {
		return Access{}, m, err
	}
	bg, err := s.breakGlass(ctx, humanID)
	if err != nil {
		return Access{}, m, err
	}
	return Compute(m, seat, f, gs, bg[agentID]), m, nil
}

// Levels is the access of one seat to every agent of its organisation — what
// a list filters by. Under the open model every agent is in it.
type Levels struct {
	Model Model
	of    map[uuid.UUID]Access
	open  Access
}

// Of is the access to one agent; an agent not in the organisation is None.
func (l Levels) Of(id uuid.UUID) Access {
	if l.Model == ModelOpen {
		return l.open
	}
	return l.of[id]
}

// Sees reports whether the agent is visible at least at level min. Under the
// open model lists are not filtered: every agent is in every list, and what a
// seat may do with it is its org role's business, as before FR-004.
func (l Levels) Sees(id uuid.UUID, min Level) bool {
	return l.Model == ModelOpen || l.Of(id).Level >= min
}

// All reports whether no filtering is needed: the open model.
func (l Levels) All(Level) bool { return l.Model == ModelOpen }

// IDs are the agents visible at least at level min (nil under the open model;
// check All first).
func (l Levels) IDs(min Level) []uuid.UUID {
	var out []uuid.UUID
	for id, a := range l.of {
		if a.Level >= min {
			out = append(out, id)
		}
	}
	return out
}

// LevelsFor computes Levels for a seat.
func (s *Store) LevelsFor(ctx context.Context, orgID, humanID uuid.UUID, role string) (Levels, error) {
	m, err := s.ModelOf(ctx, orgID)
	if err != nil {
		return Levels{}, err
	}
	if m == ModelOpen {
		return Levels{Model: m, open: Compute(m, Seat{ID: humanID, Role: role}, AgentFacts{}, nil, false)}, nil
	}
	return s.ScopedLevelsFor(ctx, orgID, humanID, role)
}

// ScopedLevelsFor computes Levels as the scoped model would, whatever the
// organisation runs now — the preview of the switch.
func (s *Store) ScopedLevelsFor(ctx context.Context, orgID, humanID uuid.UUID, role string) (Levels, error) {
	m := ModelScoped
	seat, err := s.SeatOf(ctx, orgID, humanID, role)
	if err != nil {
		return Levels{}, err
	}
	gs, err := s.grants(ctx, orgID, nil)
	if err != nil {
		return Levels{}, err
	}
	byAgent := map[uuid.UUID][]Grant{}
	for _, g := range gs {
		byAgent[g.AgentID] = append(byAgent[g.AgentID], g)
	}
	bg, err := s.breakGlass(ctx, humanID)
	if err != nil {
		return Levels{}, err
	}
	rows, err := s.pool.Query(ctx, `SELECT `+factCols+` FROM agents a WHERE a.org_id=$1`, orgID)
	if err != nil {
		return Levels{}, err
	}
	defer rows.Close()
	out := Levels{Model: m, of: map[uuid.UUID]Access{}}
	for rows.Next() {
		f, err := scanFacts(rows)
		if err != nil {
			return Levels{}, err
		}
		out.of[f.ID] = Compute(m, seat, f, byAgent[f.ID], bg[f.ID])
	}
	return out, rows.Err()
}

// Settings is an agent's visibility and its grants, as the access tab shows
// them.
type Settings struct {
	Visibility      Visibility `json:"visibility"`
	VisibilityLevel string     `json:"visibility_level"`
	Grants          []GrantRow `json:"grants"`
}

// GrantRow is a grant as the API carries it.
type GrantRow struct {
	SubjectKind string    `json:"subject_kind"`
	SubjectID   uuid.UUID `json:"subject_id"`
	Level       string    `json:"level"`
}

// SettingsOf reads an agent's visibility and grants.
func (s *Store) SettingsOf(ctx context.Context, orgID, agentID uuid.UUID) (Settings, error) {
	var st Settings
	var vis string
	if err := s.pool.QueryRow(ctx, `SELECT visibility, visibility_level FROM agents WHERE id=$1 AND org_id=$2`,
		agentID, orgID).Scan(&vis, &st.VisibilityLevel); err != nil {
		return st, err
	}
	st.Visibility = Visibility(vis)
	rows, err := s.pool.Query(ctx, `SELECT subject_kind, subject_id, level FROM agent_grants
		WHERE agent_id=$1 AND org_id=$2 ORDER BY created_at`, agentID, orgID)
	if err != nil {
		return st, err
	}
	defer rows.Close()
	st.Grants = []GrantRow{}
	for rows.Next() {
		var g GrantRow
		if err := rows.Scan(&g.SubjectKind, &g.SubjectID, &g.Level); err != nil {
			return st, err
		}
		st.Grants = append(st.Grants, g)
	}
	return st, rows.Err()
}

// SetSettings replaces an agent's visibility and grants in one transaction.
// Every subject must belong to the organisation.
func (s *Store) SetSettings(ctx context.Context, orgID, agentID, by uuid.UUID, st Settings) error {
	if !ValidVisibility(string(st.Visibility)) {
		return fmt.Errorf("%w: visibility %q", ErrInvalid, st.Visibility)
	}
	if st.VisibilityLevel != "view" && st.VisibilityLevel != "work" {
		return fmt.Errorf("%w: visibility level %q", ErrInvalid, st.VisibilityLevel)
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	tag, err := tx.Exec(ctx, `UPDATE agents SET visibility=$3, visibility_level=$4 WHERE id=$1 AND org_id=$2`,
		agentID, orgID, string(st.Visibility), st.VisibilityLevel)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return pgx.ErrNoRows
	}
	if _, err := tx.Exec(ctx, `DELETE FROM agent_grants WHERE agent_id=$1`, agentID); err != nil {
		return err
	}
	seen := map[string]bool{}
	for _, g := range st.Grants {
		if ParseGrantLevel(g.Level) == None {
			return fmt.Errorf("%w: level %q", ErrInvalid, g.Level)
		}
		var table string
		switch g.SubjectKind {
		case "human":
			table = "humans"
		case "department":
			table = "departments"
		default:
			return fmt.Errorf("%w: subject kind %q", ErrInvalid, g.SubjectKind)
		}
		k := g.SubjectKind + ":" + g.SubjectID.String()
		if seen[k] {
			return fmt.Errorf("%w: %s is granted twice", ErrInvalid, k)
		}
		seen[k] = true
		var ok bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM `+table+` WHERE id=$1 AND org_id=$2)`,
			g.SubjectID, orgID).Scan(&ok); err != nil {
			return err
		}
		if !ok {
			return fmt.Errorf("%w: no %s %s in this organisation", ErrInvalid, strings.TrimSuffix(table, "s"), g.SubjectID)
		}
		if _, err := tx.Exec(ctx, `INSERT INTO agent_grants (agent_id, org_id, subject_kind, subject_id, level, granted_by)
			VALUES ($1,$2,$3,$4,$5,$6)`, agentID, orgID, g.SubjectKind, g.SubjectID, g.Level, by); err != nil {
			return err
		}
	}
	return tx.Commit(ctx)
}

// SetOwner transfers an agent.
func (s *Store) SetOwner(ctx context.Context, orgID, agentID uuid.UUID, owner uuid.UUID) error {
	var ok bool
	if err := s.pool.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM humans WHERE id=$1 AND org_id=$2)`,
		owner, orgID).Scan(&ok); err != nil {
		return err
	}
	if !ok {
		return fmt.Errorf("%w: no person %s in this organisation", ErrInvalid, owner)
	}
	tag, err := s.pool.Exec(ctx, `UPDATE agents SET owner_id=$3 WHERE id=$1 AND org_id=$2`, agentID, orgID, owner)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return pgx.ErrNoRows
	}
	return nil
}

// BreakGlassFor is how long a break glass stays open.
const BreakGlassFor = 24 * time.Hour

// OpenBreakGlass records a break glass and returns when it expires.
func (s *Store) OpenBreakGlass(ctx context.Context, orgID, agentID, humanID uuid.UUID, reason string) (time.Time, error) {
	reason = strings.TrimSpace(reason)
	if reason == "" {
		return time.Time{}, fmt.Errorf("%w: a reason is required", ErrInvalid)
	}
	var until time.Time
	err := s.pool.QueryRow(ctx, `INSERT INTO agent_break_glass (org_id, agent_id, human_id, reason, expires_at)
		SELECT $1, $2, $3, $4, now() + make_interval(secs => $5)
		 WHERE EXISTS (SELECT 1 FROM agents WHERE id=$2 AND org_id=$1)
		RETURNING expires_at`, orgID, agentID, humanID, reason, BreakGlassFor.Seconds()).Scan(&until)
	return until, err
}
