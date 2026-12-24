package orchestrator

import (
	"context"
	"slices"

	"covey/internal/agents"
	"covey/internal/egress"
)

// webTools is the tool scope of a run whose agent has a browser, and what its
// prompt says about the web (#949). What the runtime fetches by itself nobody
// sees, so with a browser WebFetch goes, and WebSearch with it wherever the
// browser reaches a search page. Where the network rules forbid that,
// WebSearch stays: it runs at the model's provider and is the only search
// there is.
func (o *Orchestrator) webTools(ctx context.Context, agent agents.Agent) (tools []string, doc string) {
	search := o.reaches(ctx, agent, agents.SearchHost)
	doc = agents.WebDoc
	if !search {
		doc = agents.WebDocNoSearch
	}
	if !o.webTool {
		return o.RuntimeTools, doc
	}
	return slices.DeleteFunc(slices.Clone(o.RuntimeTools), func(t string) bool {
		return t == "WebFetch" || (t == "WebSearch" && search)
	}), doc
}

// reaches: the egress rules let this agent's sandbox connect to host. Rules
// that cannot be read are taken for a no.
func (o *Orchestrator) reaches(ctx context.Context, agent agents.Agent, host string) bool {
	patterns := slices.Clone(o.EgressBase)
	if o.Egress != nil {
		own, err := o.Egress.EffectiveAllowlist(ctx, agent.ID)
		if err != nil {
			o.Log.Warn("egress rules not read", "agent", agent.ID, "err", err)
			return false
		}
		patterns = append(patterns, own...)
	}
	return egress.NewAllowlist(patterns).Allows(host)
}
