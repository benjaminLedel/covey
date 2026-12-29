package orchestrator

import (
	"context"
	"strings"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/identity"
	"covey/internal/runtimes"
	"covey/internal/workspace"
)

// subscriptionEnv is where the engine reads the token of a subscription.
// #nosec G101 — the variable's name, not the token.
const subscriptionEnv = "CLAUDE_CODE_OAUTH_TOKEN"

// workspaceCredential is what an agent of a personal workspace works on: a
// token for the model gateway, never an access that others share. While the
// allowance is used up or nobody has set one, the wake is postponed like one
// without a free seat, and the task stays where it is.
func (o *Orchestrator) workspaceCredential(ctx context.Context, agent agents.Agent) (llmCredential, error) {
	al, acc, err := o.Workspaces.AllowanceAndAccess(ctx, agent.OrgID)
	if err != nil {
		return llmCredential{}, err
	}
	if !al.Open() {
		return llmCredential{}, &runtimes.Exhausted{Runtime: workspace.Name, Until: al.RenewsAt}
	}
	if !engineNeedsCredential(agent.Runtime) {
		return llmCredential{}, errNoRuntime
	}
	return o.workspaceToken(ctx, agent.ID, acc)
}

// workspaceToken builds the credential sent to the daemon after the sandbox
// starts. Shared upstream credentials never cross this boundary.
func (o *Orchestrator) workspaceToken(ctx context.Context, agentID uuid.UUID, acc workspace.Access) (llmCredential, error) {
	if acc.DirectSubscription() {
		// Only the account that stored the private token can run with it.
		return llmCredential{Token: acc.Key, EnvVar: subscriptionEnv, Label: "workspace", route: acc.Route}, nil
	}
	tok, err := o.Identity.IssueAgentToken(ctx, agentID, identity.Scope{Audience: workspace.Audience}, workspace.TokenTTL)
	if err != nil {
		return llmCredential{}, err
	}
	return llmCredential{Token: tok.Value, EnvVar: "ANTHROPIC_AUTH_TOKEN", Label: "workspace", route: acc.Route}, nil
}

// gatewayURL is the gateway beside the daemon's socket.
func gatewayURL(ws string) string {
	base := strings.TrimSuffix(ws, "/api/daemon/ws")
	return "http" + strings.TrimPrefix(base, "ws") + workspace.GatewayPath
}
