package orchestrator

import (
	"context"
	"strings"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/identity"
	"covey/internal/runtimes"
	"covey/internal/settings"
	"covey/internal/workspace"
)

// subscriptionEnv is where the engine reads the token of a subscription.
// #nosec G101 — the variable's name, not the token.
const subscriptionEnv = "CLAUDE_CODE_OAUTH_TOKEN"

// workspaceEngine points the sandbox of a workspace at the gateway; one that
// works on its owner's subscription talks to the provider itself.
func (o *Orchestrator) workspaceEngine(ctx context.Context, orgID uuid.UUID, env map[string]string) error {
	personal, err := o.Workspaces.Of(ctx, orgID)
	if err != nil || !personal {
		return err
	}
	acc, _, err := o.Workspaces.Access(ctx, orgID)
	if err != nil {
		return err
	}
	if acc.Kind != settings.AccessSubscription {
		env[workspace.EngineURLEnv] = gatewayURL(o.PublicWSURL)
	}
	return nil
}

// workspaceCredential is what an agent of a personal workspace works on: a
// token for the model gateway, never an access that others share. While the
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
	acc, ok, err := o.Workspaces.Access(ctx, agent.OrgID)
	if err != nil {
		return llmCredential{}, err
	}
	if !ok {
		return llmCredential{}, &runtimes.Exhausted{Runtime: workspace.Name, Until: al.RenewsAt}
	}
	if acc.Kind == settings.AccessSubscription {
		// The owner's own token in the owner's own sandbox, as an organisation
		// hands one out: a subscription is for the engine it was issued for,
		// not for a gateway in front of it.
		return llmCredential{Token: acc.Key, EnvVar: subscriptionEnv, Label: "workspace"}, nil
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
