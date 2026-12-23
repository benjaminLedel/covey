package orchestrator

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"covey/internal/agents"
	"covey/internal/daemon"
	"covey/internal/observability"
)

// The last page of an agent's browser (#929). The live view asks for pictures
// only while somebody watches, and a page is gone with the sandbox it was open
// in: whoever came a minute later saw nothing. So one picture is kept per
// agent, taken after its own browser actions, whether anybody watches or not.
// Each replaces the one before.

const lastPageWidth = 1280

// pageSettles is how long an action gets to show on the page.
var pageSettles = 700 * time.Millisecond

// LastPage is what an agent's browser showed last.
type LastPage struct {
	Image   []byte
	Page    map[string]any
	Steps   []daemon.LiveStep
	TakenAt time.Time
}

// LastPage returns the kept picture, or nil when there is none.
func (o *Orchestrator) LastPage(ctx context.Context, agentID uuid.UUID) (*LastPage, error) {
	var p LastPage
	var page, steps []byte
	err := o.Pool.QueryRow(ctx, `SELECT image, page, steps, taken_at FROM agent_last_pages WHERE agent_id=$1`,
		agentID).Scan(&p.Image, &page, &steps, &p.TakenAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(page, &p.Page); err != nil {
		return nil, err
	}
	return &p, json.Unmarshal(steps, &p.Steps)
}

// browserActed keeps the page after an action of the agent in its browser.
// Actions that follow quickly share a picture, and the last one always gets
// its own.
func (o *Orchestrator) browserActed(agent agents.Agent, payload json.RawMessage) {
	var ev struct {
		Action string `json:"action"`
	}
	if json.Unmarshal(payload, &ev) != nil || !strings.HasPrefix(ev.Action, "browser:") {
		return
	}
	d := o.browsers
	d.mu.Lock()
	_, busy := d.keeping[agent.ID]
	d.keeping[agent.ID] = busy // true: once more when the running one is done
	d.mu.Unlock()
	if busy {
		return
	}
	o.mu.Lock()
	base := o.base()
	o.mu.Unlock()
	o.nebenlaeufig(func() {
		for again := true; again; {
			o.keepPage(base, agent)
			d.mu.Lock()
			if again = d.keeping[agent.ID]; again {
				d.keeping[agent.ID] = false
			} else {
				delete(d.keeping, agent.ID)
			}
			d.mu.Unlock()
		}
	})
}

func (o *Orchestrator) keepPage(base context.Context, agent agents.Agent) {
	t := o.browsers.tap(agent.ID)
	if t == nil {
		return
	}
	select {
	case <-time.After(pageSettles):
	case <-t.done:
		return
	case <-base.Done():
		return
	}
	ctx, cancel := context.WithTimeout(base, browserWait+5*time.Second)
	defer cancel()
	// What is recorded at the minimal depth is not looked at, and not kept.
	if lvl, err := o.Obs.EffectiveRecordingLevel(ctx, agent.ID); err != nil || lvl == observability.LevelMinimal {
		return
	}
	rep, err := t.ask(ctx, daemon.RequestBrowser{Op: daemon.BrowserOpFrame, MaxWidth: lastPageWidth})
	if err != nil || rep.State != daemon.BrowserOpen || len(rep.Image) == 0 {
		return
	}
	page, err := json.Marshal(rep.Page)
	if err != nil {
		return
	}
	if rep.Steps == nil {
		rep.Steps = []daemon.LiveStep{}
	}
	steps, err := json.Marshal(rep.Steps)
	if err != nil {
		return
	}
	if _, err := o.Pool.Exec(ctx, `INSERT INTO agent_last_pages (agent_id, image, page, steps) VALUES ($1,$2,$3,$4)
		ON CONFLICT (agent_id) DO UPDATE SET image=EXCLUDED.image, page=EXCLUDED.page, steps=EXCLUDED.steps, taken_at=now()`,
		agent.ID, rep.Image, page, steps); err != nil {
		o.Log.Warn("last page not kept", "agent", agent.ID, "err", err)
	}
}

// hasBrowser: the browser is switched on for the organisation and granted to
// this agent.
func (o *Orchestrator) hasBrowser(ctx context.Context, agent agents.Agent) bool {
	if o.Targets == nil {
		return false
	}
	ok, err := o.Registry.HasAccess(ctx, agent.ID, "browser", "")
	if err != nil || !ok {
		return false
	}
	_, err = o.Targets.System(ctx, agent.OrgID, "browser")
	return err == nil
}
