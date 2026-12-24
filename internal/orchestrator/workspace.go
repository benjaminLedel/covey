package orchestrator

import (
	"context"
	"strings"

	"covey/internal/agents"
	"covey/internal/identity"
	"covey/internal/runtimes"
	"covey/internal/workspace"
)

// workspaceCredential is what an agent of a personal workspace works on: a
// token for the model gateway, never the platform's access itself. While the
// allowance is used up or nobody has set one, the wake is postponed like one
// without a free seat, and the task stays where it is.
func (o *Orchestrator) workspaceCredential(ctx context.Context, agent agents.Agent) (llmCredential, error) {
	al, err := o.Workspaces.Allowance(ctx, agent.OrgID)
	if err != nil {
		return llmCredential{}, err
	}
	if !al.Open() {
		return llmCredential{}, &runtimes.Exhausted{Runtime: workspace.Name, Until: al.RenewsAt}
	}
	if !engineNeedsCredential(agent.Runtime) {
		return llmCredential{}, errNoRuntime
	}
	tok, err := o.Identity.IssueAgentToken(ctx, agent.ID, identity.Scope{Audience: workspace.Audience}, workspace.TokenTTL)
	if err != nil {
		return llmCredential{}, err
	}
	return llmCredential{Token: tok.Value, EnvVar: "ANTHROPIC_AUTH_TOKEN", Label: "workspace"}, nil
}

// gatewayURL is the gateway beside the daemon's socket.
func gatewayURL(ws string) string {
	base := strings.TrimSuffix(ws, "/api/daemon/ws")
	return "http" + strings.TrimPrefix(base, "ws") + workspace.GatewayPath
}
