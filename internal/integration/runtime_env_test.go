package integration

import (
	"context"
	"log/slog"
	"net/http"
	"testing"
	"time"

	"covey/internal/backlog"
	"covey/internal/orchestrator"
)

// The environment an administrator sets on a seat has to arrive where it is
// for: in the sandbox that is started for an agent on that seat (#858). And it
// must not be able to take the place of what the platform sets — the daemon's
// connection travels in the same map.
func TestTheSeatsEnvironmentReachesTheSandbox(t *testing.T) {
	ctx := context.Background()
	prov := &recordingProvider{}
	s := newStackWith(t, stackOpts{
		provider: func(homeBase string, log *slog.Logger) orchestrator.SandboxProvider {
			prov.inner = &inprocProvider{homeBase: homeBase, log: log}
			return prov
		},
	})
	admin := login(t, s, "admin@test.local", "admin-passwort")
	agent := s.newSupportAgent("agent-with-a-time-zone")

	seat := admin.expect(http.MethodPost, "/api/v1/runtime-instances",
		map[string]string{"engine": "mock", "display_name": "Mock"}, http.StatusOK)
	id := seat["id"].(string)
	admin.expect(http.MethodPost, "/api/v1/agents/"+agent.ID.String()+"/runtime-instance",
		map[string]string{"runtime_id": id}, http.StatusOK)

	path := "/api/v1/runtime-instances/" + id + "/env"
	// Refused where it is typed: the platform's namespace, the egress route,
	// and the variable an engine takes its credential under.
	for _, env := range []map[string]string{
		{"COVEY_DAEMON_TOKEN": "made-up"},
		{"HTTPS_PROXY": "http://elsewhere.example.org:3128"},
		{"ANTHROPIC_API_KEY": "sk-made-up"},
		{"NOT A NAME": "x"},
	} {
		admin.expect(http.MethodPut, path, map[string]any{"env": env}, http.StatusBadRequest)
	}
	admin.expect(http.MethodPut, path,
		map[string]any{"env": map[string]string{"TZ": "Europe/Berlin", "MIRROR": "https://mirror.example.org"}},
		http.StatusOK)

	// Through the database and back.
	list := admin.expectList(http.MethodGet, "/api/v1/runtime-instances", nil, http.StatusOK)
	var stored map[string]any
	for _, rt := range list {
		if rt["id"] == id {
			stored, _ = rt["env"].(map[string]any)
		}
	}
	if stored["TZ"] != "Europe/Berlin" || len(stored) != 2 {
		t.Fatalf("the seat does not show what was set: %v", stored)
	}

	task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Etwas erledigen",
		"[mock:result erledigt]", "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	waitFor(t, "task done", 40*time.Second, func() bool {
		return s.taskState(task.ID) == backlog.StateDone
	})

	spec, ok := prov.last()
	if !ok {
		t.Fatal("no sandbox was started")
	}
	if spec.Env["TZ"] != "Europe/Berlin" || spec.Env["MIRROR"] != "https://mirror.example.org" {
		t.Fatalf("the seat's variables did not reach the sandbox: %v", spec.Env)
	}
	if spec.Env["COVEY_AGENT_ID"] != agent.ID.String() || spec.Env["COVEY_DAEMON_TOKEN"] == "" {
		t.Fatalf("the daemon's connection is missing beside them: %v", spec.Env)
	}

	// Replaced as a whole: an empty set clears it, and a seat that does not
	// exist is not found.
	admin.expect(http.MethodPut, path, map[string]any{"env": map[string]string{}}, http.StatusOK)
	admin.expect(http.MethodPut, "/api/v1/runtime-instances/00000000-0000-4000-8000-000000000000/env",
		map[string]any{"env": map[string]string{}}, http.StatusNotFound)
}
