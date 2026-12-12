package orchestrator

import (
	"context"
	"fmt"

	"covey/internal/access"
	"covey/internal/agents"
	"covey/internal/identity"
)

// mayDelegate decides whether agent may hand work to target (FR-004). Under
// the scoped access model an agent acts for its owner: it may give work only
// where its owner may, or a private agent would reach every colleague its
// owner cannot. An agent without an owner belongs to the organisation and
// reaches every agent that is not private. Under the open model nothing
// changes.
func (o *Orchestrator) mayDelegate(ctx context.Context, agent, target agents.Agent) (bool, string) {
	if agent.ID == target.ID || o.Pool == nil {
		return true, ""
	}
	store := access.NewStore(o.Pool)
	m, err := store.ModelOf(ctx, agent.OrgID)
	if err != nil {
		return false, "access cannot be checked"
	}
	if m != access.ModelScoped {
		return true, ""
	}
	refused := fmt.Sprintf("you may not hand work to %q: your owner has no work access to that agent — "+
		"ask a person to hand it on, or to grant access", target.Slug)
	if agent.OwnerID == nil {
		if target.Visibility == string(access.Private) {
			return false, refused
		}
		return true, ""
	}
	var role string
	if err := o.Pool.QueryRow(ctx, `SELECT role FROM humans WHERE id=$1 AND org_id=$2`,
		*agent.OwnerID, agent.OrgID).Scan(&role); err != nil {
		return false, refused
	}
	acc, _, err := store.For(ctx, agent.OrgID, *agent.OwnerID, identity.NormalizeRole(role), target.ID)
	if err != nil {
		return false, "access cannot be checked"
	}
	if acc.Level < access.Work {
		return false, refused
	}
	return true, ""
}
