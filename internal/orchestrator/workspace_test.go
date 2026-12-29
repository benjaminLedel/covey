package orchestrator

import (
	"testing"

	"github.com/google/uuid"

	"covey/internal/identity/builtin"
	"covey/internal/settings"
	"covey/internal/workspace"
)

func TestWorkspaceSubscriptionTokenSentToDaemon(t *testing.T) {
	idp, err := builtin.New(nil)
	if err != nil {
		t.Fatal(err)
	}
	o := &Orchestrator{Identity: idp}
	agent := uuid.New()
	acc := workspace.Access{Route: workspace.Route{Kind: settings.AccessSharedSubscription}, Key: "sk-ant-oat01-test"}
	shared, err := o.workspaceToken(t.Context(), agent, acc)
	if err != nil {
		t.Fatal(err)
	}
	if !shared.route.ViaGateway() || shared.EnvVar != "ANTHROPIC_AUTH_TOKEN" || shared.Token == acc.Key {
		t.Fatal("the shared subscription must use an agent token for the gateway")
	}
	if id, err := idp.VerifyAgentToken(t.Context(), shared.Token, workspace.Audience); err != nil || id != agent {
		t.Fatal("the gateway token does not identify this agent")
	}
	if _, err := idp.VerifyAgentToken(t.Context(), shared.Token, "daemon"); err == nil {
		t.Fatal("the gateway token must not grant daemon access")
	}
	acc.Kind = settings.AccessSubscription
	private, err := o.workspaceToken(t.Context(), agent, acc)
	if err != nil || private.route.ViaGateway() || private.EnvVar != subscriptionEnv || private.Token != acc.Key {
		t.Fatal("a private subscription should still go directly to the owner's engine")
	}
}
