package integration

import (
	"context"
	"net/http"
	"testing"

	"github.com/google/uuid"

	"covey/internal/daemon"
)

// A seat of a gateway engine names the instance it belongs to and what is
// served there (#859). Three things have to hold: the address is refused where
// it cannot apply, the seat's lists decide what an agent on it may be set to,
// and the address travels with the credential that is valid at it.
func TestASeatNamesItsOwnEndpoint(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")

	local := admin.expect(http.MethodPost, "/api/v1/runtime-instances",
		map[string]string{"engine": "educa-ai", "display_name": "vLLM im Keller"}, http.StatusOK)
	hosted := admin.expect(http.MethodPost, "/api/v1/runtime-instances",
		map[string]string{"engine": "educa-ai", "display_name": "educa gehostet"}, http.StatusOK)
	claude := admin.expect(http.MethodPost, "/api/v1/runtime-instances",
		map[string]string{"engine": "claude-code", "display_name": "Claude"}, http.StatusOK)
	localID, hostedID := local["id"].(string), hosted["id"].(string)
	endpoint := func(id string) string { return "/api/v1/runtime-instances/" + id + "/endpoint" }

	// An engine in front of one provider cannot be redirected: its token would
	// travel to the new address.
	admin.expect(http.MethodPut, endpoint(claude["id"].(string)),
		map[string]any{"base_url": "http://vllm.example.org:8000"}, http.StatusBadRequest)
	// A credential in the URL, and an id that would be read as a flag.
	admin.expect(http.MethodPut, endpoint(localID),
		map[string]any{"base_url": "http://ada:made-up@vllm.example.org:8000"}, http.StatusBadRequest)
	admin.expect(http.MethodPut, endpoint(localID),
		map[string]any{"models": []string{"--resume"}}, http.StatusBadRequest)

	stored := admin.expect(http.MethodPut, endpoint(localID), map[string]any{
		"base_url":      "http://vllm.example.org:8000/",
		"models":        []string{"Qwen/Qwen3-Coder", "local-small"},
		"effort_levels": []string{"low", "max"},
	}, http.StatusOK)
	if stored["base_url"] != "http://vllm.example.org:8000" {
		t.Fatalf("the address is stored without its trailing slash: %v", stored)
	}

	// The agent: on the engine, on the local seat.
	agent := s.newSupportAgent("agent-on-a-local-model")
	base := "/api/v1/agents/" + agent.ID.String()
	admin.expect(http.MethodPatch, base+"/runtime", map[string]string{"runtime": "educa-ai"}, http.StatusOK)
	admin.expect(http.MethodPost, base+"/runtime-instance", map[string]string{"runtime_id": localID}, http.StatusOK)

	// The seat's lists are THE lists — in both directions.
	admin.expect(http.MethodPatch, base+"/model", map[string]string{"model": "local-small"}, http.StatusOK)
	admin.expect(http.MethodPatch, base+"/model", map[string]string{"model": "gpt-oss-120b"}, http.StatusBadRequest)
	admin.expect(http.MethodPatch, base+"/effort", map[string]string{"effort": "max"}, http.StatusOK)
	admin.expect(http.MethodPatch, base+"/effort", map[string]string{"effort": "xhigh"}, http.StatusBadRequest)

	// The address and the ids travel with the credential of this seat …
	s.seat(t, uuid.MustParse(localID), daemon.CredAPIKey, "educa_api_token", "token-local", "lokal")
	picked, err := s.runtimes.Pick(ctx, s.orgID, agent.ID, uuid.MustParse(localID), "educa-ai", noUsage)
	if err != nil {
		t.Fatal(err)
	}
	if picked.Value != "token-local" || picked.BaseURL != "http://vllm.example.org:8000" ||
		len(picked.Models) != 2 || picked.Models[0] != "Qwen/Qwen3-Coder" {
		t.Fatalf("the credential does not carry its endpoint: %+v", picked)
	}

	// The control plane's own use of an educa token — speech, where the
	// organisation has no voice provider of its own — goes to Seven AI's
	// address. The token of a seat that points elsewhere must not go with it.
	view := admin.expect(http.MethodGet, "/api/v1/org/voice-provider", nil, http.StatusOK)
	if eff, _ := view["effective"].(map[string]any); eff["source"] == "educa" {
		t.Fatalf("the token of a seat with its own endpoint is offered to Seven AI: %v", view)
	}

	// … and moving the agent to a seat that names nothing takes both back to
	// the engine's own, with the choices the new seat does not know cleared.
	admin.expect(http.MethodPost, base+"/runtime-instance", map[string]string{"runtime_id": hostedID}, http.StatusOK)
	got, err := s.registry.Get(ctx, agent.ID)
	if err != nil {
		t.Fatal(err)
	}
	if got.Model != "" || got.Effort != "" {
		t.Fatalf("a model and a level of the old seat stayed on the agent: %q / %q", got.Model, got.Effort)
	}
	admin.expect(http.MethodPatch, base+"/model", map[string]string{"model": "gpt-oss-120b"}, http.StatusOK)

	// Clearing the endpoint puts the seat back on the engine's declaration.
	admin.expect(http.MethodPut, endpoint(localID), map[string]any{}, http.StatusOK)
	picked, err = s.runtimes.Pick(ctx, s.orgID, agent.ID, uuid.MustParse(localID), "educa-ai", noUsage)
	if err != nil {
		t.Fatal(err)
	}
	if picked.BaseURL != "" || len(picked.Models) != 0 {
		t.Fatalf("a cleared endpoint still travels: %+v", picked)
	}
	// And with the endpoint gone the token is an educa token again.
	view = admin.expect(http.MethodGet, "/api/v1/org/voice-provider", nil, http.StatusOK)
	if eff, _ := view["effective"].(map[string]any); eff["source"] != "educa" {
		t.Fatalf("a seat on the engine's own address holds an educa token: %v", view)
	}
}
