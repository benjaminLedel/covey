package httpapi

import (
	"context"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"covey/internal/agents"
)

// PlatformStats is how the installation is doing, across organisations (#1053).
//
// Figures and names, nothing from tasks or conversations: a system admin runs
// the installation, which is not the same as reading along in every
// organisation. So a failure is a cause and not its error text, a waiting
// question is an agent and an age, and personal workspaces are one sum without
// a single agent in it.
type PlatformStats struct {
	Days       int            `json:"days"`
	Orgs       []StatsOrg     `json:"orgs"`
	Agents     []StatsAgent   `json:"agents"`
	Heartbeats StatsHeartbeat `json:"heartbeats"`
	Failures   []StatsFailure `json:"failures"`
	Paused     []StatsPaused  `json:"paused"`
	Waiting    []StatsWaiting `json:"waiting"`
	Queues     []StatsQueue   `json:"queues"`
	Storage    StatsStorage   `json:"storage"`
}

// StatsUse is what runs used: every token read or written, and the list price.
type StatsUse struct {
	Runs   int64   `json:"runs"`
	Tokens int64   `json:"tokens"`
	USD    float64 `json:"usd"`
}

// StatsOrg is one organisation, or with Personal all personal workspaces.
type StatsOrg struct {
	Name     string `json:"name"`
	Personal bool   `json:"personal,omitempty"`
	StatsUse
}

type StatsAgent struct {
	ID   uuid.UUID `json:"id"`
	Name string    `json:"name"`
	Org  string    `json:"org"`
	StatsUse
}

// StatsHeartbeat: how many finished heartbeat runs there were, and how many of
// them only looked. The wiki cleanup is in neither: the wiki is its work.
type StatsHeartbeat struct {
	Runs   int64 `json:"runs"`
	Looked int64 `json:"looked"`
}

type StatsFailure struct {
	Cause  string `json:"cause"`
	Count  int    `json:"count"`
	Agents int    `json:"agents"`
}

type StatsPaused struct {
	Agent  string `json:"agent"`
	Org    string `json:"org"`
	Reason string `json:"reason"`
}

type StatsWaiting struct {
	Agent string    `json:"agent"`
	Org   string    `json:"org"`
	Since time.Time `json:"since"`
}

type StatsQueue struct {
	Agent  string    `json:"agent"`
	Org    string    `json:"org"`
	Open   int64     `json:"open"`
	Oldest time.Time `json:"oldest"`
}

// StatsStorage: TotalBytes/FreeBytes are the file system the home store lies
// on, zero where it is not on a disk of ours.
type StatsStorage struct {
	TotalBytes    int64       `json:"total_bytes"`
	FreeBytes     int64       `json:"free_bytes"`
	DatabaseBytes int64       `json:"database_bytes"`
	StoreBytes    int64       `json:"store_bytes"`
	Homes         []StatsHome `json:"homes"`
}

type StatsHome struct {
	Agent string `json:"agent"`
	Org   string `json:"org"`
	Bytes int64  `json:"bytes"`
}

// How many rows a list of the page has.
const statsRows = 10

// lookingActions matches an action that changes nothing outside the agent: it
// reads, or it writes the agent's own wiki and board. Nothing in a plugin says
// which of its actions change something, so the name decides, and one it does
// not know counts as a change: the page may say too few runs only looked, not
// too many.
const lookingActions = `(:(list|get|read|search|find|checkout|query|view|fetch|count|describe|download|inspect|check|diff|` +
	`status|logs|console|content|screenshot|navigate|scroll|viewport)(_|$))|^covey:(wiki_|set_stage$|org_chart$|style_check$|work_record$)`

// failureCause sorts an error text into a cause the page can name. Order
// matters: a used-up limit often arrives inside an API error.
func failureCause(text string) string {
	t := strings.ToLower(text)
	has := func(needles ...string) bool {
		return slices.ContainsFunc(needles, func(n string) bool { return strings.Contains(t, n) })
	}
	switch {
	case has("spend limit", "session limit", "weekly limit", "opus limit", "usage limit", "rate limit", "rate_limit", "http 429"):
		return "limit"
	case has("turn limit"):
		return "turns"
	case has("no space left"):
		return "disk"
	case has("bearer token", "token has expired", "authentication_error", "http 401", "http 403"):
		return "credential"
	case has("proxy", "connect", "stream", "timeout", "timed out", "endpoint", "http 5", "network"):
		return "connection"
	case has("exit status", "signal:", "sandbox"):
		return "crash"
	}
	return "other"
}

// handlePlatformStats — GET /api/v1/platform/statistics?days=7|30.
func (s *Server) handlePlatformStats(w http.ResponseWriter, r *http.Request) {
	days := 7
	if r.URL.Query().Get("days") == "30" {
		days = 30
	}
	out, err := s.platformStats(r.Context(), days)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, out)
}

func (s *Server) platformStats(ctx context.Context, days int) (PlatformStats, error) {
	out := PlatformStats{Days: days}
	since := time.Now().AddDate(0, 0, -days)

	const use = `count(DISTINCT COALESCE(ce.task_id::text, ce.id::text)),
		COALESCE(sum(ce.input_tokens+ce.output_tokens+ce.cache_read_tokens+ce.cache_creation_tokens),0)::bigint,
		COALESCE(sum(ce.usd),0)::float8`
	rows, err := s.Pool.Query(ctx, `
		SELECT CASE WHEN o.personal_account_id IS NULL THEN o.name ELSE '' END, o.personal_account_id IS NOT NULL, `+use+`
		FROM cost_entries ce JOIN agents a ON a.id=ce.agent_id JOIN organizations o ON o.id=a.org_id
		WHERE ce.created_at >= $1
		GROUP BY CASE WHEN o.personal_account_id IS NULL THEN o.id END, 1, 2 ORDER BY 5 DESC, 4 DESC`, since)
	if out.Orgs, err = collect(rows, err, func(r pgx.Rows, o *StatsOrg) error {
		return r.Scan(&o.Name, &o.Personal, &o.Runs, &o.Tokens, &o.USD)
	}); err != nil {
		return out, err
	}

	// From here on organisations only.
	rows, err = s.Pool.Query(ctx, `
		SELECT a.id, a.display_name, o.name, `+use+`
		FROM cost_entries ce JOIN agents a ON a.id=ce.agent_id JOIN organizations o ON o.id=a.org_id
		WHERE ce.created_at >= $1 AND o.personal_account_id IS NULL
		GROUP BY a.id, a.display_name, o.name ORDER BY 6 DESC, 5 DESC LIMIT $2`, since, statsRows)
	if out.Agents, err = collect(rows, err, func(r pgx.Rows, a *StatsAgent) error {
		return r.Scan(&a.ID, &a.Name, &a.Org, &a.Runs, &a.Tokens, &a.USD)
	}); err != nil {
		return out, err
	}

	// By agent and not by task: idx_recording_kpi leads with the agent, and
	// task by task this would read every event of every run.
	if err := s.Pool.QueryRow(ctx, `
		WITH hb AS MATERIALIZED (
			SELECT t.id, t.agent_id FROM backlog_tasks t JOIN organizations o ON o.id=t.org_id
			WHERE t.origin='heartbeat' AND t.state='done' AND t.created_at >= $1 AND t.title <> $2
			  AND o.personal_account_id IS NULL),
		acted AS MATERIALIZED (
			SELECT DISTINCT r.task_id FROM recording_events r
			WHERE r.kind='action' AND r.created_at >= $1 AND r.agent_id IN (SELECT agent_id FROM hb)
			  AND r.payload->>'action' !~ $3)
		SELECT count(*), count(*) FILTER (WHERE acted.task_id IS NULL)
		FROM hb LEFT JOIN acted ON acted.task_id=hb.id`, since, agents.WikiCleanupName, lookingActions).
		Scan(&out.Heartbeats.Runs, &out.Heartbeats.Looked); err != nil {
		return out, err
	}

	if out.Failures, err = s.platformFailures(ctx, since); err != nil {
		return out, err
	}

	rows, err = s.Pool.Query(ctx, `
		SELECT DISTINCT a.display_name, o.name, h.no_access
		FROM agent_heartbeats h JOIN agents a ON a.id=h.agent_id JOIN organizations o ON o.id=a.org_id
		WHERE h.no_access<>'' AND h.only_if<>'' AND NOT a.killed AND o.personal_account_id IS NULL
		ORDER BY 2, 1, 3`)
	if out.Paused, err = collect(rows, err, func(r pgx.Rows, p *StatsPaused) error {
		return r.Scan(&p.Agent, &p.Org, &p.Reason)
	}); err != nil {
		return out, err
	}

	rows, err = s.Pool.Query(ctx, `
		SELECT a.display_name, o.name, min(t.updated_at)
		FROM backlog_tasks t JOIN agents a ON a.id=t.agent_id JOIN organizations o ON o.id=t.org_id
		WHERE t.state='blocked' AND t.archived_at IS NULL AND NOT a.killed AND o.personal_account_id IS NULL
		  AND t.updated_at < now() - interval '1 day'
		GROUP BY a.id, a.display_name, o.name ORDER BY 3 LIMIT $1`, statsRows)
	if out.Waiting, err = collect(rows, err, func(r pgx.Rows, w *StatsWaiting) error {
		return r.Scan(&w.Agent, &w.Org, &w.Since)
	}); err != nil {
		return out, err
	}

	// A task meant for later waits on purpose.
	rows, err = s.Pool.Query(ctx, `
		SELECT a.display_name, o.name, count(*), min(t.created_at)
		FROM backlog_tasks t JOIN agents a ON a.id=t.agent_id JOIN organizations o ON o.id=t.org_id
		WHERE t.state='open' AND t.archived_at IS NULL AND NOT a.killed AND o.personal_account_id IS NULL
		  AND (t.not_before IS NULL OR t.not_before <= now()) AND t.created_at < now() - interval '1 hour'
		GROUP BY a.id, a.display_name, o.name ORDER BY 3 DESC, 4 LIMIT $1`, statsRows)
	if out.Queues, err = collect(rows, err, func(r pgx.Rows, q *StatsQueue) error {
		return r.Scan(&q.Agent, &q.Org, &q.Open, &q.Oldest)
	}); err != nil {
		return out, err
	}

	out.Storage, err = s.platformStorage(ctx)
	return out, err
}

func (s *Server) platformFailures(ctx context.Context, since time.Time) ([]StatsFailure, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT t.agent_id, COALESCE(NULLIF(t.error,''), t.result, '')
		FROM backlog_tasks t JOIN organizations o ON o.id=t.org_id
		WHERE t.state='failed' AND t.created_at >= $1 AND o.personal_account_id IS NULL`, since)
	type failed struct {
		agent uuid.UUID
		text  string
	}
	tasks, err := collect(rows, err, func(r pgx.Rows, f *failed) error { return r.Scan(&f.agent, &f.text) })
	if err != nil {
		return nil, err
	}
	count, hit := map[string]int{}, map[string]map[uuid.UUID]bool{}
	for _, f := range tasks {
		c := failureCause(f.text)
		if count[c]++; hit[c] == nil {
			hit[c] = map[uuid.UUID]bool{}
		}
		hit[c][f.agent] = true
	}
	out := make([]StatsFailure, 0, len(count))
	for c, n := range count {
		out = append(out, StatsFailure{Cause: c, Count: n, Agents: len(hit[c])})
	}
	slices.SortFunc(out, func(a, b StatsFailure) int {
		if a.Count != b.Count {
			return b.Count - a.Count
		}
		return strings.Compare(a.Cause, b.Cause)
	})
	return out, nil
}

func (s *Server) platformStorage(ctx context.Context) (StatsStorage, error) {
	var out StatsStorage
	if err := s.Pool.QueryRow(ctx, "SELECT pg_database_size(current_database())").Scan(&out.DatabaseBytes); err != nil {
		return out, err
	}
	if room, ok := s.Blobs.(interface{ Space() (int64, int64) }); ok {
		out.TotalBytes, out.FreeBytes = room.Space()
	}
	if s.Blobs != nil {
		rows, err := s.Pool.Query(ctx, "SELECT DISTINCT org_id FROM home_snapshots")
		orgs, err := collect(rows, err, func(r pgx.Rows, id *uuid.UUID) error { return r.Scan(id) })
		if err != nil {
			return out, err
		}
		for _, id := range orgs {
			out.StoreBytes += s.storeSize(ctx, id)
		}
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT a.display_name, o.name, max(h.total_size)
		FROM home_snapshots h JOIN agents a ON a.id=h.agent_id JOIN organizations o ON o.id=a.org_id
		WHERE o.personal_account_id IS NULL
		GROUP BY a.id, a.display_name, o.name ORDER BY 3 DESC LIMIT 5`)
	out.Homes, err = collect(rows, err, func(r pgx.Rows, h *StatsHome) error {
		return r.Scan(&h.Agent, &h.Org, &h.Bytes)
	})
	return out, err
}

// collect reads a query's rows into a list that is never nil, so the page gets
// [] and not null.
func collect[T any](rows pgx.Rows, err error, scan func(pgx.Rows, *T) error) ([]T, error) {
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []T{}
	for rows.Next() {
		var v T
		if err := scan(rows, &v); err != nil {
			return nil, err
		}
		out = append(out, v)
	}
	return out, rows.Err()
}
